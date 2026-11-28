#!/usr/bin/env bash
# Packages a built KAMO for players on Linux or macOS: the KAMO folder, packed as
# KAMO-<version>-<Linux|macOS>-<arch>.tar.gz, and SHA256SUMS-<OS>-<arch>.txt, all in --out-dir.
# Linux copies use the system's SDL2. macOS has no system SDL: the libraries KAMO loads from
# outside the system are copied next to it. No ROM, BIOS or save is ever included.
# Works with the bash 3.2 that macOS ships.

usage() {
    cat <<'EOF'
Usage: tools/kamo_package.sh [--build-dir DIR] [--out-dir DIR] [--allow-stub]
  --build-dir DIR   the build to package (default build-recomp)
  --out-dir DIR     where the KAMO folder and the archive go (default dist)
  --allow-stub      also package a --stub build, to try this script (named *-stub; it cannot play)
  -h, --help        this help
EOF
}
die() { code=$1; shift; echo "kamo_package.sh: $*" >&2; exit "$code"; }
bad_usage() { echo "kamo_package.sh: $*" >&2; usage >&2; exit 2; }

build_dir=
out=
allow_stub=0
while [ $# -gt 0 ]; do
    case $1 in
        --build-dir|--out-dir)
            [ $# -ge 2 ] || bad_usage "$1 needs a value"
            if [ "$1" = --build-dir ]; then build_dir=$2; else out=$2; fi
            shift 2 ;;
        --allow-stub) allow_stub=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) bad_usage "unknown option: $1" ;;
    esac
done
case $(uname -s) in
    Linux) os=Linux ;;
    Darwin) os=macOS ;;
    *) die 2 "this script is for Linux and macOS; on Windows use tools/kamo_package.ps1" ;;
esac

# Paths on the command line are relative to the current folder.
here=$(pwd)
root=$(cd "$(dirname "$0")/.." && pwd -P) || die 1 "cannot find the repository"
[ -n "$build_dir" ] || build_dir="$root/build-recomp"
[ -n "$out" ] || out="$root/dist"
case $build_dir in /*) ;; *) build_dir="$here/$build_dir" ;; esac
case $out in /*) ;; *) out="$here/$out" ;; esac
cd "$root" || die 1 "cannot enter $root"
build=$build_dir
[ -f "$build/KAMO" ] || die 2 "no KAMO in $build: build it first (tools/kamo_build.sh)"
generated=$(sed -n 's/^KAMO_GENERATED_DIR:[A-Z]*=//p' "$build/CMakeCache.txt" 2>/dev/null)
suffix=
if ! ls "$generated"/recompiled_*.cpp >/dev/null 2>&1; then
    [ "$allow_stub" = 1 ] || die 2 "$build was built without a ROM (tools/kamo_build.sh --stub); build it with your ROM"
    suffix=-stub
    echo "Packaging a stub build, which cannot play (--allow-stub)."
fi
version=$(sed -n 's/^project(KAMORecomp VERSION \([0-9.]*\).*/\1/p' recomp/CMakeLists.txt)
[ -n "$version" ] || die 1 "cannot read the version from recomp/CMakeLists.txt"
arch=$(uname -m)
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
copy() { cp "$1" "$2" || die 1 "cannot copy $1"; }

# ---- macOS: the libraries next to KAMO ------------------------------------------------------
# Every library KAMO loads from outside the system (/usr/lib, /System) is copied next to it,
# with the references to it changed to @executable_path/<name>. Changing a Mach-O file voids
# its signature, so each one is signed again (ad hoc) at the end.

# The libraries a Mach-O file loads, without its own name.
deps_of() {
    self=$(otool -D "$1" | sed -n 2p)
    otool -L "$1" | awk -v self="$self" 'NR > 1 && !/:$/ && $1 != self { print $1 }'
}
rpaths_of() {
    otool -l "$1" | awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") } rpath && $1 == "path" { print $2 }'
}
# The file a reference names: an absolute path, @executable_path/... (KAMO's folder),
# @loader_path/... (the folder of the file that loads it) or @rpath/... (that file's LC_RPATH
# entries, then KAMO's).
resolve_lib() {  # reference, the file that loads it
    case $1 in
        /*) [ -f "$1" ] && { echo "$1"; return 0; } ;;
        @executable_path/*) [ -f "$build/${1#@executable_path/}" ] && { echo "$build/${1#@executable_path/}"; return 0; } ;;
        @loader_path/*) [ -f "$(dirname "$2")/${1#@loader_path/}" ] && { echo "$(dirname "$2")/${1#@loader_path/}"; return 0; } ;;
        @rpath/*)
            for rp in $(rpaths_of "$2") $(rpaths_of "$build/KAMO"); do
                case $rp in
                    @loader_path*) rp="$(dirname "$2")${rp#@loader_path}" ;;
                    @executable_path*) rp="$build${rp#@executable_path}" ;;
                esac
                [ -f "$rp/${1#@rpath/}" ] && { echo "$rp/${1#@rpath/}"; return 0; }
            done ;;
    esac
    return 1
}
# Copies a library into the package under `name`, named @executable_path/<name>, and queues
# it so the libraries it loads are copied too.
add_lib() {  # source file, name
    cp -L "$1" "$pkg/$2" && chmod u+w "$pkg/$2" &&
        install_name_tool -id "@executable_path/$2" "$pkg/$2" 2>/dev/null || die 1 "cannot copy $1"
    sources+=("$1"); copies+=("$pkg/$2")
}
bundle_macos_libraries() {
    sources=("$build/KAMO"); copies=("$pkg/KAMO")
    i=0
    while [ "$i" -lt "${#sources[@]}" ]; do
        src=${sources[$i]}
        for ref in $(deps_of "$src"); do
            case $ref in /usr/lib/*|/System/*) continue ;; esac
            lib=$(resolve_lib "$ref" "$src") || die 1 "cannot find $ref, which $src loads"
            name=${ref##*/}
            if [ ! -f "$pkg/$name" ]; then
                add_lib "$lib" "$name"
                # sdl2-compat (SDL2 over SDL3) opens libSDL3 itself at run time, so it is not a
                # reference: copy it under the name(s) the library asks for, which it looks for
                # in its own folder.
                sdl3=
                for wanted in $(strings -a "$lib" | sed -n 's|^.*\(libSDL3[.0-9]*\.dylib\)$|\1|p' | sort -u); do
                    if [ -e "$pkg/$wanted" ]; then
                        sdl3=${sdl3:-$wanted}   # already copied
                    elif [ -n "$sdl3" ]; then
                        ln -s "$sdl3" "$pkg/$wanted"
                    else
                        for dir in "$(dirname "$lib")" "$(brew --prefix sdl3 2>/dev/null)/lib" /opt/homebrew/lib /usr/local/lib; do
                            [ -f "$dir/$wanted" ] && { sdl3=$wanted; add_lib "$dir/$wanted" "$wanted"; break; }
                        done
                        [ -n "$sdl3" ] || die 1 "$name opens $wanted at run time and it was not found (brew install sdl3)"
                    fi
                done
            fi
            install_name_tool -change "$ref" "@executable_path/$name" "${copies[$i]}" 2>/dev/null ||
                die 1 "cannot point ${copies[$i]} at $name"
        done
        i=$((i + 1))
    done
    for file in "${copies[@]}"; do
        codesign --force --sign - "$file" >/dev/null 2>&1 || die 1 "cannot sign $file"
    done
    for file in "${copies[@]}"; do
        for ref in $(deps_of "$file"); do
            case $ref in /usr/lib/*|/System/*|@executable_path/*) ;; *) die 1 "$file still loads $ref" ;; esac
        done
        codesign --verify "$file" >/dev/null 2>&1 || die 1 "$file has no valid signature"
    done
    echo "Copied next to KAMO:$(cd "$pkg" && for f in *.dylib; do [ -e "$f" ] && printf ' %s' "$f"; done)"
}

# ---- the package ---------------------------------------------------------------------------
pkg="$out/KAMO"
rm -rf "$pkg"
mkdir -p "$pkg/assets/fonts" "$pkg/assets/kamo" "$pkg/licenses" || die 1 "cannot create $pkg"
copy "$build/KAMO" "$pkg/KAMO"
copy "$build/assets/fonts/LatoLatin-Bold.ttf" "$pkg/assets/fonts/"
copy "$build/assets/fonts/LatoLatin-Regular.ttf" "$pkg/assets/fonts/"
copy assets/logo/kamo-logo.png "$pkg/assets/kamo/logo.png"
copy assets/icon/kamo-icon.png "$pkg/assets/kamo/icon.png"
cp -R assets/menu "$pkg/assets/kamo/menu" || die 1 "cannot copy assets/menu"
copy recomp/package/README.txt "$pkg/"
copy LICENSE "$pkg/licenses/KAMO-LICENSE.txt"
copy THIRD_PARTY_NOTICES.md "$pkg/licenses/THIRD_PARTY_NOTICES.md"
copy external/gbarecomp/LICENSE "$pkg/licenses/GBARecomp-LICENSE.md"
copy external/gbarecomp/external/arm-recomp-core/LICENSE "$pkg/licenses/arm-recomp-core-LICENSE.txt"
copy external/gbarecomp/external/rbengine/LICENSE "$pkg/licenses/rbengine-LICENSE.txt"
copy external/gbarecomp/external/recomp-net/LICENSE "$pkg/licenses/recomp-net-LICENSE.txt"
copy external/recomp-ui/LICENSE "$pkg/licenses/recomp-ui-LICENSE.txt"
copy external/recomp-ui/assets/common/fonts/NOTICE.md "$pkg/licenses/recomp-ui-fonts-NOTICE.md"
if [ "$os" = macOS ]; then bundle_macos_libraries; fi

# Never ship game content.
bad=$(find "$pkg" -type f \( -iname '*.gba' -o -iname '*.bin' -o -iname '*.sav' -o -iname '*.state' \
    -o -iname '*.paired' -o -iname '*.cfg' \))
[ -z "$bad" ] || die 1 "game or player files in the package: $bad"

archive="KAMO-$version-$os-$arch$suffix.tar.gz"
sums="SHA256SUMS-$os-$arch$suffix.txt"
rm -f "$out/$archive" "$out/$sums"
# COPYFILE_DISABLE: no macOS "._" metadata files in the archive.
(cd "$out" && COPYFILE_DISABLE=1 tar -czf "$archive" KAMO) || die 1 "cannot write $archive"
(cd "$out" && sha256 "$archive" > "$sums") || die 1 "cannot write $sums"
echo "KAMO $version packaged in $out"
echo "  $archive  $(du -k "$out/$archive" | awk '{ printf "%.1f MB", $1 / 1024 }')"
echo "  $sums"
