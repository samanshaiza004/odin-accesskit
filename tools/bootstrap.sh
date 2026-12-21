#!/bin/sh
set -eu
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/.." && pwd -P)
MODE=linker
LINKAGE=static
usage() {
    echo 'Usage: bootstrap.sh [--cache-root DIRECTORY] [--shared] [--library-directory | --runtime-library]' >&2
}
while [ "$#" -gt 0 ]; do
    case "$1" in
        --cache-root) [ "$#" -ge 2 ] || { usage; exit 2; }; ACCESSKIT_CACHE_ROOT=$2; shift 2 ;;
        --shared) LINKAGE=shared; shift ;;
        --library-directory) MODE=directory; shift ;;
        --runtime-library) MODE=runtime; shift ;;
        *) usage; exit 2 ;;
    esac
done
if [ "$MODE" = runtime ] && [ "$LINKAGE" != shared ]; then
    echo '--runtime-library requires --shared: the static library has no runtime file.' >&2
    exit 2
fi

# Output by mode:
#   default              linker flags for -extra-linker-flags
#   --library-directory  the directory for -collection:accesskit_c
#   --runtime-library    (with --shared) the shared library to ship beside the app
# --shared selects the release's shared library (macOS only in this helper).
# Shared consumers also build with -define:ACCESSKIT_SHARED=true.

# Download and verify the pinned upstream binary distribution. The ZIP is
# intentionally retained for offline builds and other targets. Only the
# current platform library and redistributable notices are expanded.
accesskit_linker_flags() {
	version=0.23.1
	file_manifest="$SCRIPT_DIR/accesskit-c-$version-files.sha256"
	url="https://github.com/AccessKit/accesskit-c/releases/download/$version/accesskit-c-$version.zip"
	sha='35b7ca8a6f1e038b5da35e1e9e5a0adaed9bfcf21e1496d29598fbbadcc7043f'
	cache_root="${ACCESSKIT_CACHE_ROOT:-$REPO_ROOT/.deps/accesskit}"
	archive="$cache_root/accesskit-c-$version.zip"
	distribution="$cache_root/accesskit-c-$version"
	case "$(uname -s)" in
		Linux)
			platform=linux
			case "$(uname -m)" in
				x86_64|amd64) arch=x86_64 ;;
				*) echo "AccessKit $version Linux static library does not support architecture '$(uname -m)'." >&2; return 1 ;;
			esac
			;;
		Darwin)
			platform=macos
			case "$(uname -m)" in
				arm64|aarch64) arch=arm64 ;;
				x86_64) arch=x86_64 ;;
				*) echo "AccessKit $version macOS static library does not support architecture '$(uname -m)'." >&2; return 1 ;;
			esac
			;;
		*) echo "AccessKit $version static bootstrap does not support this OS in this helper (got $(uname -s))." >&2; return 1 ;;
	esac
	if [ "$LINKAGE" = shared ] && [ "$platform" != macos ]; then
		echo "AccessKit $version shared linkage is supported on macOS and Windows only (got $(uname -s))." >&2
		return 1
	fi
	mkdir -p "$cache_root"
	if [ ! -f "$archive" ]; then
		command -v curl >/dev/null 2>&1 || { echo 'AccessKit bootstrap requires curl.' >&2; return 127; }
		download=$(mktemp "$cache_root/.download.XXXXXX") || return 1
		if ! curl --fail --location --silent --show-error "$url" -o "$download"; then
			rm -f "$download"
			echo "AccessKit $version download failed: $url" >&2
			return 1
		fi
		if command -v shasum >/dev/null 2>&1; then
			download_sha=$(shasum -a 256 "$download" | awk '{print $1}') || { rm -f "$download"; return 1; }
		elif command -v sha256sum >/dev/null 2>&1; then
			download_sha=$(sha256sum "$download" | awk '{print $1}') || { rm -f "$download"; return 1; }
		else
			rm -f "$download"
			echo 'AccessKit bootstrap requires shasum or sha256sum.' >&2
			return 127
		fi
		if [ "$download_sha" != "$sha" ]; then
			rm -f "$download"
			echo "AccessKit $version archive SHA-256 mismatch. Expected $sha; got $download_sha. Download: $url" >&2
			return 1
		fi
		# Concurrent bootstraps may publish the same immutable, checksum-verified
		# archive. Replacing it is safe because both bytes have the pinned digest.
		if ! mv -f "$download" "$archive"; then
			rm -f "$download"
			return 1
		fi
	fi
	sha256_file() {
		if command -v shasum >/dev/null 2>&1; then
			shasum -a 256 "$1" | awk '{print $1}'
		elif command -v sha256sum >/dev/null 2>&1; then
			sha256sum "$1" | awk '{print $1}'
		else
			echo 'AccessKit bootstrap requires shasum or sha256sum.' >&2
			return 127
		fi
	}
	[ -f "$file_manifest" ] || { echo "AccessKit $version extracted-file manifest is missing: $file_manifest" >&2; return 1; }
	actual_sha=$(sha256_file "$archive") || return 1
	if [ "$actual_sha" != "$sha" ]; then
		echo "AccessKit $version archive SHA-256 mismatch. Expected $sha; got $actual_sha. Cached archive: $archive" >&2
		return 1
	fi

	command -v unzip >/dev/null 2>&1 || { echo 'AccessKit bootstrap requires unzip.' >&2; return 127; }
	if [ "$LINKAGE" = shared ]; then
		relative_library="lib/$platform/$arch/shared/libaccesskit.dylib"
	else
		relative_library="lib/$platform/$arch/static/libaccesskit.a"
	fi
	package_prefix="accesskit-c-$version/"
	zip_entries=$(unzip -Z1 "$archive") || { echo "Could not list verified AccessKit archive: $archive" >&2; return 1; }
	for relative in "$relative_library" include/accesskit.h LICENSE-APACHE LICENSE-MIT LICENSE.chromium AUTHORS; do
		entry="$package_prefix$relative"
		printf '%s\n' "$zip_entries" | grep -Fqx "$entry" || {
			echo "Verified AccessKit $version archive is missing required entry: $entry" >&2
			return 1
		}
		expected_sha=$(awk -v wanted="$relative" '$2 == wanted { print $1 }' "$file_manifest")
		[ -n "$expected_sha" ] || { echo "AccessKit $version extracted-file manifest has no hash for: $relative" >&2; return 1; }
		destination="$distribution/$relative"
		if [ -f "$destination" ]; then
			cached_sha=$(sha256_file "$destination") || return 1
			[ "$cached_sha" = "$expected_sha" ] && continue
		fi
		mkdir -p "$(dirname -- "$destination")" || return 1
		temporary=$(mktemp "$destination.tmp.XXXXXX") || return 1
		if ! unzip -p "$archive" "$entry" > "$temporary"; then
			rm -f "$temporary"
			echo "AccessKit $version extraction failed for verified entry: $entry" >&2
			return 1
		fi
		extracted_sha=$(sha256_file "$temporary") || { rm -f "$temporary"; return 1; }
		if [ "$extracted_sha" != "$expected_sha" ]; then
			rm -f "$temporary"
			echo "AccessKit $version extracted-file SHA-256 mismatch for $relative. Expected $expected_sha; got $extracted_sha." >&2
			return 1
		fi
		chmod 644 "$temporary" || { rm -f "$temporary"; return 1; }
		if ! mv -f "$temporary" "$destination"; then
			rm -f "$temporary"
			return 1
		fi
		published_sha=$(sha256_file "$destination") || return 1
		if [ "$published_sha" != "$expected_sha" ]; then
			echo "AccessKit $version published-file SHA-256 mismatch for $relative. Expected $expected_sha; got $published_sha." >&2
			return 1
		fi
	done
	library="$distribution/$relative_library"
	[ -f "$library" ] || { echo "AccessKit $version library was not published: $library" >&2; return 1; }
	[ -f "$distribution/include/accesskit.h" ] || { echo "AccessKit $version C contract header was not published: $distribution/include/accesskit.h" >&2; return 1; }
	for notice in LICENSE-APACHE LICENSE-MIT LICENSE.chromium AUTHORS; do
		[ -f "$distribution/$notice" ] || { echo "AccessKit $version notice was not published: $distribution/$notice" >&2; return 1; }
	done
	library_directory="$distribution/lib/$platform/$arch/$LINKAGE"
    if [ "$MODE" = directory ]; then
        printf '%s\n' "$library_directory"
    elif [ "$MODE" = runtime ]; then
        printf '%s\n' "$library"
    elif [ "$LINKAGE" = shared ]; then
        # The dylib's install name is @rpath/libaccesskit.dylib and it loads
        # its own frameworks. This rpath finds it in the cache for development
        # builds; packaged apps set their own rpath and bundle the dylib.
        printf '%s\n' "-Wl,-rpath,\"$library_directory\""
    elif [ "$platform" = linux ]; then
        printf '%s\n' '-ldl -lpthread -lm'
    else
        printf '%s\n' '-framework AppKit -framework Foundation -framework CoreFoundation -lobjc -lc++'
    fi
}

accesskit_linker_flags
