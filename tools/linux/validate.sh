#!/usr/bin/env bash
# Checks the GTK 4 platform on Linux: X11 and Wayland, at scale 1 and 2, with
# real input, an input method, HiDPI and AT-SPI. See docs/platforms.md.
#
#   tools/linux/validate.sh [--backend x11|weston|sway|all] [--scale 1|2|all]
#                           [--no-build]
#
# It runs in the Linux container (`run.sh`) and builds the fixture program
# first. With `--local` it runs on this Linux host instead: it needs the
# tools of the container image, a built fixture (`zig build
# gtk-validate-fixture`, set FABRUM_FIXTURE to its path), and for x11 a
# running display.
#
# Each combination writes snapshots, logs and `results.tsv` to
# `.tools/validate/<backend>-x<scale>/`. The exit status is 0 when no check
# failed. A skipped check (no input device) is not a failure.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
backends=(x11 weston sway)
scales=(1 2)
build=1
local_run=0

while [ $# -gt 0 ]; do
    case "$1" in
    --backend) shift; [ "$1" = all ] && backends=(x11 weston sway) || backends=("$1") ;;
    --scale) shift; [ "$1" = all ] && scales=(1 2) || scales=("$1") ;;
    --no-build) build=0 ;;
    --local) local_run=1 ;;
    *) echo "validate.sh: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

if [ "$local_run" = 0 ] && [ "$build" = 1 ]; then
    "$here/run.sh" zig build gtk-validate-fixture || exit 1
fi

status=0
for backend in "${backends[@]}"; do
    for scale in "${scales[@]}"; do rm -rf "$root/.tools/validate/$backend-x$scale"; done
done
for backend in "${backends[@]}"; do
    for scale in "${scales[@]}"; do
        echo "=== $backend, scale $scale"
        if [ "$local_run" = 1 ]; then
            if [ "$backend" = x11 ]; then
                dbus-run-session -- xvfb-run -a -s "-screen 0 1280x800x24" "$here/validate-session.sh" "$backend" "$scale" || status=1
            else
                dbus-run-session -- "$here/validate-session.sh" "$backend" "$scale" || status=1
            fi
        else
            display=()
            [ "$backend" = x11 ] && display=(--xvfb)
            log=$(mktemp)
            "$here/run.sh" "${display[@]}" tools/linux/validate-session.sh "$backend" "$scale" >"$log" 2>&1 || status=1
            grep -v '^dbus-daemon\|^SpiRegistry\|^Not connected to the ibus bus\|^dbus-run-session: ignoring' "$log"
            rm -f "$log"
        fi
    done
done

# one table of every result
echo
echo "Summary (PASS, FAIL or SKIP per check):"
results=()
for backend in "${backends[@]}"; do
    for scale in "${scales[@]}"; do results+=("$root/.tools/validate/$backend-x$scale/results.tsv"); done
done
awk -F'\t' '
    FNR == 1 { column = FILENAME; sub(/.*validate\//, "", column); sub(/\/results.tsv/, "", column); columns[++n] = column }
    { if (!($1 in seen)) { seen[$1] = 1; order[++m] = $1 } cell[$1, n] = $2 }
    END {
        printf "%-58s", "check"
        for (i = 1; i <= n; i++) printf " %-9s", columns[i]
        printf "\n"
        for (j = 1; j <= m; j++) {
            printf "%-58s", substr(order[j], 1, 58)
            for (i = 1; i <= n; i++) printf " %-9s", ((order[j], i) in cell) ? cell[order[j], i] : "-"
            printf "\n"
        }
    }' "${results[@]}"
[ "$status" = 0 ] && echo "All checks passed." || echo "Some checks failed."
exit "$status"
