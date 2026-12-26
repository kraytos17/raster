#!/bin/sh
# Download the Khronos glTF sample models into DIR (default assets/models) with
# SHA-256 verification. The binaries are gitignored; this script is the
# reproducible way to materialize the collection in docs/sample-models.md.
#
# usage: fetch-sample-models.sh [DIR]
set -eu

dir=${1:-assets/models}
mkdir -p "$dir"
base="https://raw.githubusercontent.com/KhronosGroup/glTF-Sample-Models/main/2.0"

# A failed or interrupted download leaves nothing behind.
partial=
trap 'rm -f "$partial"' EXIT
trap 'exit 1' HUP INT TERM

digest() {
	sha256sum "$1" | cut -d' ' -f1
}

fetch() {
	name=$1
	sha=$2
	file="$dir/$name.glb"
	if [ -f "$file" ]; then
		if [ "$(digest "$file")" = "$sha" ]; then
			echo "ok $name (cached)"
			return
		fi
		echo "refresh $name (checksum mismatch)"
	fi
	echo "fetch $name"
	partial="$file.tmp"
	curl -fsSL --max-time 300 -o "$partial" "$base/$name/glTF-Binary/$name.glb"
	actual=$(digest "$partial")
	if [ "$actual" != "$sha" ]; then
		echo "checksum mismatch for $name: got $actual want $sha" >&2
		exit 1
	fi
	mv "$partial" "$file"
	echo "ok $name"
}

fetch DamagedHelmet a1e3b04de97b11de564ce6e53b95f02954a297f0008183ac63a4f5974f6b32d8
fetch BoomBox 84c32a396684d0b329bbe60428f5cb89c5f447356ccf359b0374856653eca331
fetch Duck 65bf938f54d6073e619e76e007820bbf980cdc3dc0daec0d94830ffc4ae54ab5
fetch Lantern 2d7ea69e1f4b7f5b9f00854978b20f41b9effa392272c50f4c98b5a8db3152b2
fetch Avocado 85ae91e60ed519f53a7e2096508837fedd446dcc450f8e05678b7a204679bd12
fetch BrainStem ddda3a53b5c9771f992463034a430340ba2bac571e5869c723f7cba4976e9174
fetch VertexColorTest 58006bdcff8084339da0f6e24400160890638c16dbcb83c362ccaf150e8c6e10

echo "done: $dir"
