#!/bin/sh
set -eu
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd -P)
ODIN=${ODIN:-odin}
CC=${CC:-cc}
AR=${AR:-ar}
CACHE_ROOT=${ACCESSKIT_CACHE_ROOT:-$ROOT/.deps/accesskit}
while [ "$#" -gt 0 ]; do
    case "$1" in
        --odin) ODIN=$2; shift 2 ;;
        --cache-root) CACHE_ROOT=$2; shift 2 ;;
        *) echo 'Usage: check.sh [--odin PATH] [--cache-root DIRECTORY]' >&2; exit 2 ;;
    esac
done
ACCESSKIT_CACHE_ROOT=$CACHE_ROOT
export ACCESSKIT_CACHE_ROOT ODIN
cd "$ROOT"
FLAGS=$(sh tools/bootstrap.sh --cache-root "$CACHE_ROOT")
LIBDIR=$(sh tools/bootstrap.sh --cache-root "$CACHE_ROOT" --library-directory)
python3 tools/generate_constants.py --check --cache-root "$CACHE_ROOT"
EXTERNAL=''
INTEGRITY_CACHE=''
cleanup() {
    [ -z "$EXTERNAL" ] || rm -rf "$EXTERNAL"
    [ -z "$INTEGRITY_CACHE" ] || rm -rf "$INTEGRITY_CACHE"
}
trap cleanup EXIT HUP INT TERM

# Use a private cache copy to prove that the bootstrap repairs an extracted
# library even when its complete source archive is already verified and cached.
INTEGRITY_CACHE=$(mktemp -d "${TMPDIR:-/tmp}/odin-accesskit-integrity.XXXXXX")
cp "$CACHE_ROOT/accesskit-c-0.23.1.zip" "$INTEGRITY_CACHE/accesskit-c-0.23.1.zip"
sh tools/bootstrap.sh --cache-root "$INTEGRITY_CACHE" >/dev/null
case "$(uname -s):$(uname -m)" in
    Linux:x86_64|Linux:amd64) INTEGRITY_RELATIVE=lib/linux/x86_64/static/libaccesskit.a ;;
    Darwin:arm64|Darwin:aarch64) INTEGRITY_RELATIVE=lib/macos/arm64/static/libaccesskit.a ;;
    Darwin:x86_64) INTEGRITY_RELATIVE=lib/macos/x86_64/static/libaccesskit.a ;;
    *) echo 'AccessKit corruption test does not support this host.' >&2; exit 1 ;;
esac
INTEGRITY_LIBRARY="$INTEGRITY_CACHE/accesskit-c-0.23.1/$INTEGRITY_RELATIVE"
python3 -c 'from pathlib import Path; import sys; p=Path(sys.argv[1]); data=p.read_bytes(); p.write_bytes(bytes([data[0] ^ 0xff]) + data[1:])' "$INTEGRITY_LIBRARY"
sh tools/bootstrap.sh --cache-root "$INTEGRITY_CACHE" >/dev/null
EXPECTED_LIBRARY_SHA=$(awk -v relative="$INTEGRITY_RELATIVE" '$2 == relative { print $1 }' tools/accesskit-c-0.23.1-files.sha256)
ACTUAL_LIBRARY_SHA=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$INTEGRITY_LIBRARY")
[ "$ACTUAL_LIBRARY_SHA" = "$EXPECTED_LIBRARY_SHA" ] || { echo 'AccessKit extracted-library corruption was not repaired.' >&2; exit 1; }
echo 'AccessKit extracted-library corruption repaired from verified archive.'

mkdir -p out
HEADER="$CACHE_ROOT/accesskit-c-0.23.1/include"
"$CC" -std=c11 -Wall -Wextra -Werror -Wpedantic -I "$HEADER" tests/abi_contract/accesskit_abi_contract.c -o out/contract
out/contract
"$CC" -std=c11 -Wall -Wextra -Werror -Wpedantic -I "$HEADER" -c tests/abi_contract/accesskit_abi_round_trip.c -o out/round_trip.o
"$AR" rcs out/libodin_accesskit_abi_probe.a out/round_trip.o
"$ODIN" check accesskit -no-entry-point "-collection:accesskit_c=$LIBDIR"

# Static linkage, the default.
"$ODIN" test accesskit "-collection:accesskit_c=$LIBDIR" "-extra-linker-flags:$FLAGS -L\"$ROOT/out\"" -out:out/accesskit_tests
EXTERNAL=$(mktemp -d "${TMPDIR:-/tmp}/odin-accesskit-consumer.XXXXXX")
cp examples/minimal_tree/main.odin "$EXTERNAL/main.odin"
(cd "$EXTERNAL"; "$ODIN" build . "-collection:accesskit=$ROOT" "-collection:accesskit_c=$LIBDIR" "-extra-linker-flags:$FLAGS" "-out:$EXTERNAL/consumer"; "$EXTERNAL/consumer")

if [ "$(uname -s)" = Darwin ]; then
    if otool -L "$EXTERNAL/consumer" | grep -Fq libaccesskit; then
        echo 'Static consumer unexpectedly loads a shared AccessKit library.' >&2
        exit 1
    fi
    sh tools/run_macos.sh --smoke

    # Shared linkage: the same tests against libaccesskit.dylib.
    SHARED_FLAGS=$(sh tools/bootstrap.sh --cache-root "$CACHE_ROOT" --shared)
    SHARED_LIBDIR=$(sh tools/bootstrap.sh --cache-root "$CACHE_ROOT" --shared --library-directory)
    SHARED_RUNTIME=$(sh tools/bootstrap.sh --cache-root "$CACHE_ROOT" --shared --runtime-library)
    SHARED_DEFINE=-define:ACCESSKIT_SHARED=true
    mkdir -p out/shared
    "$ODIN" check accesskit -no-entry-point "$SHARED_DEFINE" "-collection:accesskit_c=$SHARED_LIBDIR"
    "$ODIN" test accesskit "$SHARED_DEFINE" "-collection:accesskit_c=$SHARED_LIBDIR" "-extra-linker-flags:$SHARED_FLAGS -L\"$ROOT/out\"" -keep-executable -out:out/shared/accesskit_tests
    otool -L out/shared/accesskit_tests | grep -Fq '@rpath/libaccesskit.dylib' ||
        { echo 'Shared binding tests do not load @rpath/libaccesskit.dylib.' >&2; exit 1; }

    # The bootstrap's development rpath finds the cached dylib from any
    # working directory.
    (cd "$EXTERNAL"; "$ODIN" build . "-collection:accesskit=$ROOT" "$SHARED_DEFINE" "-collection:accesskit_c=$SHARED_LIBDIR" "-extra-linker-flags:$SHARED_FLAGS" "-out:$EXTERNAL/shared-consumer"; "$EXTERNAL/shared-consumer")

    # A relocatable build finds the dylib only through its own rpath: it must
    # fail to start without the dylib beside it, then run once it is copied.
    mkdir "$EXTERNAL/relocatable"
    (cd "$EXTERNAL"; "$ODIN" build . "-collection:accesskit=$ROOT" "$SHARED_DEFINE" "-collection:accesskit_c=$SHARED_LIBDIR" '-extra-linker-flags:-Wl,-rpath,@executable_path' "-out:$EXTERNAL/relocatable/consumer")
    if "$EXTERNAL/relocatable/consumer" 2>"$EXTERNAL/relocatable.log"; then
        echo 'Relocatable shared consumer started without libaccesskit.dylib.' >&2
        exit 1
    fi
    grep -Fq '@rpath/libaccesskit.dylib' "$EXTERNAL/relocatable.log" ||
        { cat "$EXTERNAL/relocatable.log" >&2; echo 'Relocatable shared consumer failed for another reason.' >&2; exit 1; }
    cp "$SHARED_RUNTIME" "$EXTERNAL/relocatable/libaccesskit.dylib"
    "$EXTERNAL/relocatable/consumer"
    echo 'Shared consumer resolves @rpath/libaccesskit.dylib at load time.'

    sh tools/run_macos.sh --shared --smoke
else
    # Shared linkage is not offered for Linux: the release .so has no SONAME.
    if sh tools/bootstrap.sh --cache-root "$CACHE_ROOT" --shared >/dev/null 2>&1; then
        echo 'bootstrap.sh --shared unexpectedly succeeded on this host.' >&2
        exit 1
    fi
    if "$ODIN" check accesskit -no-entry-point -define:ACCESSKIT_SHARED=true "-collection:accesskit_c=$LIBDIR" >"$EXTERNAL/shared-check.log" 2>&1; then
        echo 'ACCESSKIT_SHARED=true unexpectedly compiled on this host.' >&2
        exit 1
    fi
    grep -Fq 'ACCESSKIT_SHARED is supported on Windows and macOS only' "$EXTERNAL/shared-check.log" ||
        { cat "$EXTERNAL/shared-check.log" >&2; echo 'ACCESSKIT_SHARED=true failed for another reason.' >&2; exit 1; }
    echo 'Shared AccessKit linkage is rejected on this host.'
fi
