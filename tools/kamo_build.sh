#!/usr/bin/env bash
# Builds the recompiled KAMO (KAMO and KAMOViewProbe) on Linux or macOS with a RAM watchdog.
# The generated game is large: each compile job can take ~2 GB. The build is stopped if
# available memory falls below --min-free-gb, so a build can never exhaust the machine.
# Works with the bash 3.2 that macOS ships.

usage() {
    cat <<'EOF'
Usage: tools/kamo_build.sh [options]
  --jobs N          compile jobs (default 6; each can take ~2 GB of RAM)
  --min-free-gb GB  stop the build when available RAM falls below this (default 5)
  --build-dir DIR   build folder (default build-recomp, or build-stub with --stub)
  --rom FILE        first build the recompiler and recompile your ROM into generated/
                    (needed once, and again after changing recomp/game.toml)
  --stub            compile check without a ROM: links an empty game that cannot play
  -h, --help        this help
EOF
}
die() { code=$1; shift; echo "kamo_build.sh: $*" >&2; exit "$code"; }
bad_usage() { echo "kamo_build.sh: $*" >&2; usage >&2; exit 2; }

jobs=6
min_free_gb=5
build_dir=
rom=
stub=0
while [ $# -gt 0 ]; do
    case $1 in
        --jobs|--min-free-gb|--build-dir|--rom)
            [ $# -ge 2 ] || bad_usage "$1 needs a value"
            case $1 in
                --jobs) jobs=$2 ;;
                --min-free-gb) min_free_gb=$2 ;;
                --build-dir) build_dir=$2 ;;
                --rom) rom=$2 ;;
            esac
            shift 2 ;;
        --stub) stub=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) bad_usage "unknown option: $1" ;;
    esac
done
case $jobs in ''|*[!0-9]*) bad_usage "--jobs needs a whole number" ;; esac
[ "$jobs" -ge 1 ] || bad_usage "--jobs needs at least 1"
case $min_free_gb in ''|.|*[!0-9.]*|*.*.*) bad_usage "--min-free-gb needs a number of GB" ;; esac
if [ -n "$rom" ] && [ "$stub" = 1 ]; then bad_usage "--rom and --stub do not go together"; fi

os=$(uname -s)
case $os in
    Linux|Darwin) ;;
    *) die 2 "this script is for Linux and macOS; on Windows use tools/kamo_build.ps1" ;;
esac

# Paths on the command line are relative to the current folder; the build runs from the
# repository root.
here=$(pwd)
root=$(cd "$(dirname "$0")/.." && pwd -P) || die 1 "cannot find the repository"
if [ -z "$build_dir" ]; then
    if [ "$stub" = 1 ]; then build_dir="$root/build-stub"; else build_dir="$root/build-recomp"; fi
fi
case $build_dir in /*) ;; *) build_dir="$here/$build_dir" ;; esac
if [ -n "$rom" ]; then
    case $rom in /*) ;; *) rom="$here/$rom" ;; esac
    [ -f "$rom" ] || die 2 "ROM not found: $rom"
fi
cd "$root" || die 1 "cannot enter $root"
[ -f external/gbarecomp/CMakeLists.txt ] && [ -f external/recomp-ui/recomp_ui.cmake ] ||
    die 2 "the submodules are missing: git submodule update --init --recursive external/gbarecomp external/recomp-ui"
command -v cmake >/dev/null 2>&1 || die 2 "cmake not found (see recomp/README.md)"
command -v ninja >/dev/null 2>&1 || command -v ninja-build >/dev/null 2>&1 ||
    die 2 "ninja not found (see recomp/README.md)"
if [ -n "$rom" ]; then command -v python3 >/dev/null 2>&1 || die 2 "python3 not found (see recomp/README.md)"; fi
mkdir -p "$build_dir" || die 1 "cannot create $build_dir"
build=$(cd "$build_dir" && pwd -P)

cfg=(-G Ninja -DCMAKE_BUILD_TYPE=Release)
if [ "$os" = Darwin ] && command -v brew >/dev/null 2>&1; then
    cfg+=("-DCMAKE_PREFIX_PATH=$(brew --prefix)")   # Homebrew's SDL2
fi

# Memory a new process can get without swapping, in MB: MemAvailable on Linux; the free,
# inactive and speculative pages on macOS.
available_mb() {
    if [ "$os" = Linux ]; then
        awk '$1 == "MemAvailable:" { printf "%d\n", $2 / 1024; exit }' /proc/meminfo
    else
        vm_stat | awk -v page="$(sysctl -n hw.pagesize 2>/dev/null)" '
            /page size of/ { for (i = 1; i < NF; i++) if ($i == "of") page = $(i + 1) }
            /^Pages (free|inactive|speculative):/ { pages += $NF }
            END { printf "%d\n", pages * page / 1048576 }'
    fi
}
gb() { awk -v mb="$1" 'BEGIN { printf "%.1f", mb / 1024 }'; }
min_free_mb=$(awk -v gb="$min_free_gb" 'BEGIN { printf "%d", gb * 1024 }')

if [ -n "$rom" ]; then
    log="$build/recompile.log"
    echo "Building the recompiler (build-gbarecomp) and recompiling the ROM into generated/b8ke..."
    if ! { cmake -S external/gbarecomp -B build-gbarecomp "${cfg[@]}" &&
           cmake --build build-gbarecomp --target gba_recompile -j "$jobs" &&
           GBARECOMP_CORE="$root/build-gbarecomp/gba_recompile" python3 external/gbarecomp/tools/cli.py build \
               --rom "$rom" --output generated/b8ke --config recomp/game.toml --codegen-shards 64 --force
         } > "$log" 2>&1; then
        tail -n 20 "$log"
        die 1 "recompiling failed (log: $log)"
    fi
fi

# Always name the game to link, so a stub can never end up in a real build.
if [ "$stub" = 1 ]; then
    generated="$build/stub-generated"
    stub_source=external/gbarecomp/tools/bios_smoke/dispatch_stub.cpp   # GBARecomp's empty dispatch table
    mkdir -p "$generated" || die 1 "cannot create $generated"
    cmp -s "$stub_source" "$generated/dispatch_table.cpp" || cp "$stub_source" "$generated/dispatch_table.cpp" ||
        die 1 "cannot copy $stub_source"
else
    generated="$root/generated/b8ke/generated"
    [ -f "$generated/dispatch_table.cpp" ] ||
        die 2 "no recompiled game in generated/b8ke: run once with --rom <your ROM> (or --stub for a compile check)"
fi

echo "Configuring $build..."
if ! cmake -S recomp -B "$build" "${cfg[@]}" "-DKAMO_GENERATED_DIR=$generated" > "$build/configure.log" 2>&1; then
    tail -n 20 "$build/configure.log"
    exit 1
fi
ninja=$(sed -n 's/^CMAKE_MAKE_PROGRAM:[A-Z]*=//p' "$build/CMakeCache.txt")
[ -n "$ninja" ] || ninja=ninja

avail=$(available_mb)
case $avail in ''|*[!0-9]*) die 1 "cannot read the available memory" ;; esac
if [ "$avail" -lt "$min_free_mb" ]; then
    echo "ABORTED: available RAM $(gb "$avail") GB is already below $min_free_gb GB."
    echo "Close other programs, or use fewer jobs and a lower floor (8 GB machine: --jobs 2 --min-free-gb 2)."
    exit 3
fi

# Ninja runs in the background and the watchdog stops it with SIGTERM; ninja then stops its
# compile jobs itself.
echo "Building KAMO and KAMOViewProbe with $jobs jobs (log: $build/build.log)..."
"$ninja" -C "$build" -j "$jobs" KAMO KAMOViewProbe > "$build/build.log" 2> "$build/build.err" &
pid=$!
trap 'kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; echo "build stopped"; exit 130' INT TERM
lowest=$avail
while kill -0 "$pid" 2>/dev/null; do
    avail=$(available_mb)
    case $avail in ''|*[!0-9]*) sleep 2; continue ;; esac
    [ "$avail" -lt "$lowest" ] && lowest=$avail
    if [ "$avail" -lt "$min_free_mb" ]; then
        kill -TERM "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        echo "ABORTED: available RAM $(gb "$avail") GB is below $min_free_gb GB"
        exit 3
    fi
    sleep 2
done
trap - INT TERM
code=0
wait "$pid" || code=$?
echo "build exit=$code, lowest available RAM $(gb "$lowest") GB"
grep -h -i -E " error|FAILED|undefined reference" "$build/build.log" "$build/build.err" | head -n 15
if [ "$stub" = 1 ] && [ "$code" = 0 ]; then echo "(stub build: an empty game for compile checks; it cannot play)"; fi
exit "$code"
