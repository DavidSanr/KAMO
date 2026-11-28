#!/usr/bin/env bash
# Standard test suite for the recompiled KAMO build on Linux and macOS: the same tests as
# tools/kamo_test.ps1, one PASS/FAIL line per test.
# Needs the ROM path in local/rom.ini ("path = ..."). KAMO boots without a BIOS.
# All runs are windowless and muted. Output goes to --out-dir (default: $TMPDIR/kamo-test-<time>).
# Works with the bash 3.2 that macOS ships.

tests="boot link2 link4 subgames net-delay net-rollback peers4"
usage() {
    cat <<EOF
Usage: tools/kamo_test.sh [--build-dir DIR] [--out-dir DIR] [--only TEST,...]
  --build-dir DIR   the build to test (default build-recomp)
  --out-dir DIR     logs, input scripts and screenshots (default \$TMPDIR/kamo-test-<time>)
  --only LIST       some of: ${tests// /,}
  -h, --help        this help
EOF
}
die() { code=$1; shift; echo "kamo_test.sh: $*" >&2; exit "$code"; }
bad_usage() { echo "kamo_test.sh: $*" >&2; usage >&2; exit 2; }

build_dir=
out=
only=
while [ $# -gt 0 ]; do
    case $1 in
        --build-dir|--out-dir|--only)
            [ $# -ge 2 ] || bad_usage "$1 needs a value"
            case $1 in
                --build-dir) build_dir=$2 ;;
                --out-dir) out=$2 ;;
                --only) only=$(echo "$2" | tr -d ' ') ;;
            esac
            shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) bad_usage "unknown option: $1" ;;
    esac
done
for name in $(echo "$only" | tr ',' ' '); do
    case " $tests " in *" $name "*) ;; *) bad_usage "unknown test: $name" ;; esac
done
want() {
    [ -z "$only" ] && return 0
    case ",$only," in *",$1,"*) return 0 ;; esac
    return 1
}

# Paths on the command line are relative to the current folder; the tests run from the
# repository root, so a relative ROM path in local/rom.ini is relative to the root.
here=$(pwd)
root=$(cd "$(dirname "$0")/.." && pwd -P) || die 2 "cannot find the repository"
[ -n "$build_dir" ] || build_dir="$root/build-recomp"
case $build_dir in /*) ;; *) build_dir="$here/$build_dir" ;; esac
if [ -z "$out" ]; then
    tmp=${TMPDIR:-/tmp}
    out="${tmp%/}/kamo-test-$(date +%Y%m%d-%H%M%S)"
fi
case $out in /*) ;; *) out="$here/$out" ;; esac
cd "$root" || die 2 "cannot enter $root"

rom=
if [ -f local/rom.ini ]; then
    rom=$(awk 'tolower($0) ~ /^[ \t]*path[ \t]*=/ { sub(/^[^=]*=/, ""); gsub(/^[ \t\r]+|[ \t\r]+$/, ""); print; exit }' local/rom.ini)
fi
[ -n "$rom" ] || die 2 "No 'path =' line in local/rom.ini"
case $rom in /*) ;; *) rom="$root/$rom" ;; esac
[ -f "$rom" ] || die 2 "ROM not found: $rom"
exe="$build_dir/KAMO"
probe="$build_dir/KAMOViewProbe"
[ -x "$exe" ] && [ -x "$probe" ] ||
    die 2 "no KAMO and KAMOViewProbe in $build_dir: build them with tools/kamo_build.sh (Windows: tools/kamo_test.ps1)"
if want net-delay || want net-rollback; then
    command -v python3 >/dev/null 2>&1 || die 2 "python3 not found"
fi
loopback="$root/external/gbarecomp/tests/link/view_network_loopback.py"
inputs="$root/tools/kamo_test_inputs"
mkdir -p "$out" || die 2 "cannot create $out"
export SDL_AUDIODRIVER=dummy SDL_VIDEODRIVER=dummy
export SDL_AUDIO_DRIVER=dummy SDL_VIDEO_DRIVER=dummy   # the same for SDL3 under sdl2-compat

failed=0
report() {  # name, 1 when it passed, detail
    if [ "$2" = 1 ]; then result=PASS; else result=FAIL; failed=1; fi
    printf '%-13s %s  %s\n' "$1" "$result" "$3"
}
# The first line in the given log files (or the files under given folders) that names a problem.
first_problem() {
    find "$@" -type f 2>/dev/null | sort | while IFS= read -r file; do
        grep -h -I -i -E 'missing|desync|mismatch|error|refus' "$file"
    done | grep -v -i -E '^rbe: ' | head -n 1
}
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# Button script, as New-MenuScript in kamo_test.ps1: press A on every console every 45 frames
# until <until>, then walk around. Usage: menu_script FILE PLAYERS UNTIL FRAMES [OFFSET]
menu_script() {
    awk -v n="$2" -v upto="$3" -v frames="$4" -v off="${5:-0}" '
        function row(f, keys,   i, line) {
            if (f - off < 1) return
            line = f - off
            for (i = 1; i <= n; i++) line = line " " keys[i]
            print line
        }
        BEGIN {
            split("1 1 1 1", press); split("0 0 0 0", lift)
            split("16 32 16 32", walk); split("17 33 18 34", jump)
            for (f = 600; f < upto; f += 45) { row(f, press); row(f + 6, lift) }
            for (f = upto; f < frames; f += 40) { row(f, walk); row(f + 10, jump) }
        }' > "$1"
}

if want boot; then
    log="$out/boot.log"
    "$exe" --rom "$rom" --frames 900 --no-window > "$log" 2>&1
    code=$?
    ok=0
    [ "$code" = 0 ] && grep -q -i "cpu_backend=static-recompiled" "$log" && ok=1
    report boot "$ok" "exit=$code $(first_problem "$log")"
fi

for n in 2 4; do
    want "link$n" || continue
    script="$out/link$n.inputs"
    menu_script "$script" "$n" 3000 6000
    log="$out/link$n.log"
    "$probe" "$rom" none cold "$out/link$n" "$n" 6000 "$script" > "$log" 2>&1
    code=$?
    problem=$(first_problem "$log")
    ok=0
    [ "$code" = 0 ] && [ -z "$problem" ] && ok=1
    report "link$n" "$ok" "exit=$code $problem (screens: $out/link$n-seat*.ppm)"
done

# Four consoles open each multiplayer sub-game (Speed Eaters, Crackity Hack, Kirby Wave Ride)
# from the Sub-Games menu and play it with scripted input. A missed function fails the run.
# The scripts in tools/kamo_test_inputs are the ones kamo_test.ps1 writes (its random presses
# come from .NET's System.Random), so both suites press the same buttons. Regenerate them
# with kamo_test.ps1 if its sub-game script changes.
if want subgames; then
    fails=
    for game in 0 1 2; do
        log="$out/sub$game.log"
        "$probe" "$rom" none cold "$out/sub$game" 4 7200 "$inputs/sub$game.inputs" > "$log" 2>&1
        code=$?
        problem=$(first_problem "$log")
        if [ "$code" != 0 ] || [ -n "$problem" ]; then
            fails="$fails${fails:+; }game$game exit=$code $problem"
        fi
    done
    ok=0
    [ -z "$fails" ] && ok=1
    report subgames "$ok" "$fails (screens: $out/sub*-seat0.ppm)"
fi

if want net-delay || want net-rollback; then
    warm="$out/warm2"
    echo "1 0 0" > "$out/none.inputs"
    "$probe" "$rom" none cold "$warm" 2 590 "$out/none.inputs" > "$out/warm2.log" 2>&1
    menu_script "$out/net.inputs" 2 3000 4190 590
    for mode in delay rollback; do
        want "net-$mode" || continue
        dir="$out/net-$mode"
        log="$out/net-$mode.log"
        rollback=
        [ "$mode" = rollback ] && rollback=--rollback
        python3 "$loopback" "$probe" "$rom" none "$warm.state" "$dir" --inputs "$out/net.inputs" \
            --frames 3600 --widths 240,240 $rollback > "$log" 2>&1
        code=$?
        pass=$(grep -i -E '^PASS' "$log" | head -n 1)
        problem=$(first_problem "$log" "$dir")
        ok=0
        [ "$code" = 0 ] && [ -n "$pass" ] && ok=1
        report "net-$mode" "$ok" "$pass $problem"
    done
fi

if want peers4; then
    dir="$out/peers4"
    mkdir -p "$dir"
    session=$((RANDOM + 1000))
    pids=
    for i in 0 1 2 3; do
        args=(--rom "$rom" --frames 900 --netplay-players 4 --netplay-seat "$i" --netplay-session "$session"
              --netplay-bind "127.0.0.1:$((7845 + i))" --netplay-checkpoint "$dir/p$i.paired")
        [ "$i" -gt 0 ] && args+=(--netplay-peer 127.0.0.1:7845)
        (cd "$dir" && exec "$exe" "${args[@]}") > "$dir/o$i.txt" 2> "$dir/e$i.txt" &
        pids="$pids $!"
    done
    deadline=$((SECONDS + 300))
    codes=
    for pid in $pids; do
        while kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do sleep 1; done
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            codes="$codes,timeout"
        else
            wait "$pid"
            codes="$codes,$?"
        fi
    done
    codes=${codes#,}
    count=0
    for file in "$dir"/*.paired; do [ -f "$file" ] && count=$((count + 1)); done
    distinct=0
    if [ "$count" -gt 0 ]; then
        distinct=$(sha256 "$dir"/*.paired | awk '{ print $1 }' | sort -u | awk 'END { print NR }')
    fi
    ok=0
    [ "$codes" = "0,0,0,0" ] && [ "$count" = 4 ] && [ "$distinct" = 1 ] && ok=1
    report peers4 "$ok" "exits=$codes checkpoints=$count distinct=$distinct $(first_problem "$dir"/e*.txt)"
fi

echo "logs: $out"
exit "$failed"
