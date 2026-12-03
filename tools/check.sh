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
"$ODIN" test accesskit "-collection:accesskit_c=$LIBDIR" "-extra-linker-flags:$FLAGS -L\"$ROOT/out\"" -out:out/accesskit_tests
EXTERNAL=$(mktemp -d "${TMPDIR:-/tmp}/odin-accesskit-consumer.XXXXXX")
cp examples/minimal_tree/main.odin "$EXTERNAL/main.odin"
(cd "$EXTERNAL"; "$ODIN" build . "-collection:accesskit=$ROOT" "-collection:accesskit_c=$LIBDIR" "-extra-linker-flags:$FLAGS" "-out:$EXTERNAL/consumer"; "$EXTERNAL/consumer")
if [ "$(uname -s)" = Darwin ]; then
    sh tools/run_macos.sh --smoke
fi
