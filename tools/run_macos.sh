#!/bin/sh
set -eu

# An exact gate: Linux, MSYS, and other Unix systems cannot build AppKit hosts.
if [ "$(uname -s)" != Darwin ]; then
    echo 'The native macOS example requires macOS (Darwin).' >&2
    exit 1
fi
SMOKE=''
SHARED=0
for argument in "$@"; do
    case "$argument" in
        --smoke) [ -z "$SMOKE" ] || { echo 'Usage: sh tools/run_macos.sh [--shared] [--smoke]' >&2; exit 2; }; SMOKE=--smoke ;;
        --shared) SHARED=1 ;;
        *) echo 'Usage: sh tools/run_macos.sh [--shared] [--smoke]' >&2; exit 2 ;;
    esac
done

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd -P)
EXAMPLE_DIR="$REPO_ROOT/examples/macos"
BUILD_DIR="$EXAMPLE_DIR/build"
ODIN=${ODIN:-odin}
case "$(uname -m)" in
    arm64|aarch64) CLANG_ARCH=arm64; ODIN_TARGET=darwin_arm64 ;;
    x86_64) CLANG_ARCH=x86_64; ODIN_TARGET=darwin_amd64 ;;
    *) echo "Unsupported macOS architecture: $(uname -m)" >&2; exit 1 ;;
esac
cd "$REPO_ROOT"
# bootstrap.sh verifies AccessKit C 0.23.1 and honors ACCESSKIT_CACHE_ROOT.
if [ "$SHARED" -eq 1 ]; then
    # --shared links libaccesskit.dylib; the bootstrap's rpath finds it in the
    # cache. The host shim still needs AppKit, which the dylib links only for
    # itself.
    ACCESSKIT_FLAGS="$(sh "$SCRIPT_DIR/bootstrap.sh" --shared) -framework AppKit -framework Foundation"
    ACCESSKIT_LIBRARY_DIRECTORY=$(sh "$SCRIPT_DIR/bootstrap.sh" --shared --library-directory)
    ACCESSKIT_DEFINE=-define:ACCESSKIT_SHARED=true
    BUILD_DIR="$BUILD_DIR/shared"
else
    ACCESSKIT_FLAGS=$(sh "$SCRIPT_DIR/bootstrap.sh")
    ACCESSKIT_LIBRARY_DIRECTORY=$(sh "$SCRIPT_DIR/bootstrap.sh" --library-directory)
    ACCESSKIT_DEFINE=-define:ACCESSKIT_SHARED=false
fi
mkdir -p "$BUILD_DIR"
xcrun clang -arch "$CLANG_ARCH" -fobjc-arc -fmodules -Wall -Wextra -Werror \
    -mmacosx-version-min=11.0 -c "$EXAMPLE_DIR/host.m" -o "$BUILD_DIR/host.o"
xcrun libtool -static -o "$BUILD_DIR/libodin_accesskit_example_host.a" "$BUILD_DIR/host.o"
"$ODIN" build examples/macos -collection:accesskit=. -target:"$ODIN_TARGET" \
    "-collection:accesskit_c=$ACCESSKIT_LIBRARY_DIRECTORY" "$ACCESSKIT_DEFINE" \
    "-collection:accesskit_example_host=$BUILD_DIR" \
    -out:"$BUILD_DIR/macos-example" \
    "-extra-linker-flags:$ACCESSKIT_FLAGS"
if [ "$SHARED" -eq 1 ]; then
    otool -L "$BUILD_DIR/macos-example" | grep -Fq '@rpath/libaccesskit.dylib' ||
        { echo 'Shared macOS example does not load @rpath/libaccesskit.dylib.' >&2; exit 1; }
fi
if [ -n "$SMOKE" ]; then exec "$BUILD_DIR/macos-example" --smoke; fi
exec "$BUILD_DIR/macos-example"
