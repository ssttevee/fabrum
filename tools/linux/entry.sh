#!/usr/bin/env bash
# Runs inside the container. Starts a session bus and the chosen display
# server, then runs the command. FABRUM_DISPLAY is none, xvfb or weston.
set -euo pipefail

mkdir -p "$XDG_RUNTIME_DIR" "$HOME"
chmod 700 "$XDG_RUNTIME_DIR"

if [ -z "${FABRUM_IN_SESSION:-}" ]; then
    export FABRUM_IN_SESSION=1
    exec dbus-run-session -- "$0" "$@"
fi

pids=()
cleanup() {
    for pid in "${pids[@]:-}"; do
        [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
    done
}
trap cleanup EXIT

wait_for() { # wait_for <description> <test command...>
    local what=$1
    shift
    for _ in $(seq 1 100); do
        "$@" 2>/dev/null && return 0
        sleep 0.1
    done
    echo "entry.sh: $what did not start" >&2
    return 1
}

case "${FABRUM_DISPLAY:-none}" in
none) ;;
xvfb)
    Xvfb :99 -screen 0 "${FABRUM_SCREEN:-1280x800x24}" -nolisten tcp >/tmp/xvfb.log 2>&1 &
    pids+=($!)
    export DISPLAY=:99
    export GDK_BACKEND=x11
    wait_for Xvfb xdpyinfo -display :99 >/dev/null
    ;;
weston)
    weston --backend=headless --renderer=pixman --socket=wayland-fabrum \
        --width="${FABRUM_WIDTH:-1280}" --height="${FABRUM_HEIGHT:-800}" >/tmp/weston.log 2>&1 &
    pids+=($!)
    export WAYLAND_DISPLAY=wayland-fabrum
    export GDK_BACKEND=wayland
    wait_for Weston test -S "$XDG_RUNTIME_DIR/wayland-fabrum"
    ;;
*)
    echo "entry.sh: FABRUM_DISPLAY must be none, xvfb or weston" >&2
    exit 2
    ;;
esac

# not exec: the trap must stop the display server afterwards
set +e
"$@"
status=$?
exit "$status"
