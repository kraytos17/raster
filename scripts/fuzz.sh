#!/bin/sh
# Build, run and replay the fuzz targets in fuzz/.
#
# usage: fuzz.sh build <target|all>
#        fuzz.sh run <target> [seconds]
#        fuzz.sh replay <target|all>
#        fuzz.sh min <target>
#        fuzz.sh cov <target>
#        fuzz.sh afl <target>
#
# Targets are Odin packages exporting LLVMFuzzerTestOneInput. Odin emits
# LLVM IR (-build-mode:llvm-ir), clang adds coverage and AddressSanitizer,
# and libFuzzer is linked at the end. Linux x86-64 only.
# OPT=none rebuilds a target without optimisation, to tell whether a
# finding depends on it. JOBS=N runs N libFuzzer forks in `run`.
set -eu

odin=${ODIN_BIN:-odin}
clang=${CLANG:-clang}
clangxx=${CLANGXX:-clang++}
opt=${OPT:-speed}
here=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$here"

target_list="gltf meshopt images tga hdr obj draco rmat lod_cache input text simd raster encoders"

max_len() {
	case $1 in
	gltf|images) echo 65536 ;;
	meshopt|tga|hdr|obj) echo 16384 ;;
	draco) echo 32768 ;;
	rmat|text) echo 4096 ;;
	lod_cache) echo 8192 ;;
	input) echo 128 ;;
	simd) echo 8192 ;;
	raster) echo 4096 ;;
	encoders) echo 4096 ;;
	*) echo 4096 ;;
	esac
}

# libdraco sizes its buffers from the header before it can fail, gigabytes
# from a few bytes, so the targets that reach it get a higher limit.
malloc_limit() {
	case $1 in
	draco|gltf) echo 4096 ;;
	*) echo 2048 ;;
	esac
}

rss_limit() {
	case $1 in
	draco|gltf) echo 10240 ;;
	*) echo 4096 ;;
	esac
}

sanitize_flags() {
	case $1 in
	gltf|rmat) echo "-define:RASTER_LOAD_THREADS=1" ;;
	*) echo "" ;;
	esac
}

all_targets() {
	for t in $target_list; do
		[ "$t" = spike ] || printf '%s\n' "$t"
	done
}

native_lib() {
	lib=bin/fuzz/native/libraster_native.a
	if [ -f "$lib" ] && [ -z "$(find native scripts/native.sh -newer "$lib" -print -quit 2>/dev/null)" ]; then
		return
	fi
	mkdir -p bin/fuzz/native
	for source in native/*.cpp native/meshoptimizer/*.cpp; do
		object="bin/fuzz/native/$(basename "$source" .cpp).o"
		"$clangxx" -O1 -g -fPIC -std=c++17 -fsanitize=fuzzer-no-link,address \
			-c "$source" -o "$object"
	done
	rm -f "$lib"
	ar rcs "$lib" bin/fuzz/native/*.o
}

build_one() {
	t=$1
	dir=bin/fuzz/$t
	mkdir -p "$dir"
	# shellcheck disable=SC2086
	"$odin" build "fuzz/$t" -collection:src=src -build-mode:llvm-ir \
		-use-single-module -no-entry-point -sanitize:address -debug \
		-o:$opt -microarch:x86-64-v3 $(sanitize_flags "$t") -out:"$dir"
	ll=$(ls "$dir"/*.ll | head -1)
	# If Odin's own ASan instrumentation is in the IR already, clang must
	# not instrument it a second time; coverage flags it either way.
	if grep -q '__asan_report' "$ll"; then
		cflags=fuzzer-no-link
	else
		cflags=fuzzer-no-link,address
	fi
	"$clang" -c -x ir "$ll" -O2 -g -march=x86-64-v3 \
		-fsanitize=$cflags -o "$dir/$t.o"
	"$clangxx" -fsanitize=fuzzer,address "$dir/$t.o" \
		bin/fuzz/native/libraster_native.a /usr/lib/libbasisu_encoder.a \
		-ldraco -lwebp -lzstd -lm -lpthread -o "$dir/fuzz"
}

build() {
	native_lib
	case $1 in
	all) for t in $(all_targets); do build_one "$t"; done ;;
	*) case " $target_list " in *" $1 "*) build_one "$1" ;; *)
		echo "fuzz.sh: unknown target $1" >&2; exit 2 ;; esac ;;
	esac
}

seeds() {
	python3 scripts/fuzz-seeds.py "$@"
}

run() {
	seeds
	t=$1
	seconds=${2:-60}
	bin=bin/fuzz/$t/fuzz
	[ -x "$bin" ] || { echo "fuzz.sh: build $t first" >&2; exit 1; }
	mkdir -p "bin/fuzz/corpus/$t" "bin/fuzz/artifacts/$t" "fuzz/seeds/$t" "fuzz/regressions/$t"
	set --
	[ "$t" = text ] && set -- "$@" -close_fd_mask=2
	if [ -f "fuzz/dict/$t.dict" ]; then
		set -- "$@" "-dict=fuzz/dict/$t.dict"
	fi
	if [ -n "${JOBS:-}" ]; then
		set -- "$@" "-fork=$JOBS"
	fi
	"$bin" "bin/fuzz/corpus/$t" "fuzz/seeds/$t" "fuzz/regressions/$t" \
		-max_total_time="$seconds" -max_len="$(max_len "$t")" \
		-timeout=10 -rss_limit_mb="$(rss_limit "$t")" -malloc_limit_mb="$(malloc_limit "$t")" \
		-artifact_prefix="bin/fuzz/artifacts/$t/" -print_final_stats=1 "$@"
}

replay() {
	seeds
	case $1 in
	all) for t in $(all_targets); do replay_one "$t"; done ;;
	*) replay_one "$1" ;;
	esac
}

replay_one() {
	t=$1
	bin=bin/fuzz/$t/fuzz
	[ -x "$bin" ] || { echo "fuzz.sh: build $t first" >&2; exit 1; }
	count=0
	for f in fuzz/seeds/$t/* fuzz/regressions/$t/*; do
		[ -f "$f" ] || continue
		count=$((count + 1))
		if ! out=$("$bin" "$f" 2>&1); then
			printf '%s\n' "$out"
			echo "$t: $f fails" >&2
			exit 1
		fi
	done
	echo "$t: replayed $count inputs"
}

min() {
	seeds
	t=$1
	mkdir -p bin/fuzz/min/$t
	"bin/fuzz/$t/fuzz" -merge=1 "bin/fuzz/min/$t" \
		"bin/fuzz/corpus/$t" "fuzz/seeds/$t" "fuzz/regressions/$t" >/dev/null
	rm -rf "bin/fuzz/corpus/$t"
	mkdir -p "bin/fuzz/corpus/$t"
	cp "bin/fuzz/min/$t"/* "bin/fuzz/corpus/$t"/ 2>/dev/null || true
}

cov() {
	seeds
	t=$1
	"bin/fuzz/$t/fuzz" -runs=0 -print_coverage=1 \
		"bin/fuzz/corpus/$t" "fuzz/seeds/$t" "fuzz/regressions/$t" 2>&1 | tail -5
}

afl() {
	seeds
	t=$1
	dir=bin/fuzz/$t
	cc=$(command -v afl-clang-lto || command -v afl-clang-fast)
	[ -n "$cc" ] || { echo "fuzz.sh: afl-clang-lto not found" >&2; exit 1; }
	AFL_USE_ASAN=1 "$cc" -c -x ir "$(ls "$dir"/*.ll | head -1)" -O2 -g -march=x86-64-v3 -o "$dir/$t.afl.o"
	"$cc" "$dir/$t.afl.o" bin/fuzz/native/libraster_native.a \
		/usr/lib/libbasisu_encoder.a -ldraco -lwebp -lzstd -lm -lpthread \
		-o "$dir/afl"
	mkdir -p "bin/fuzz/afl-in/$t"
	cp bin/fuzz/corpus/$t/* fuzz/seeds/$t/* "bin/fuzz/afl-in/$t"/ 2>/dev/null || true
	echo "run: afl-fuzz -i bin/fuzz/afl-in/$t -o bin/fuzz/afl/$t -- $dir/afl"
}

case ${1:-} in
build) build "${2:?target}" ;;
seeds) shift; seeds "$@" ;;
run) run "${2:?target}" "${3:-60}" ;;
replay) replay "${2:?target}" ;;
min) min "${2:?target}" ;;
cov) cov "${2:?target}" ;;
afl) afl "${2:?target}" ;;
*)
	echo "usage: fuzz.sh {build|seeds|run|replay|min|cov|afl} <target> [seconds]" >&2
	exit 2 ;;
esac
