#!/usr/bin/env bash
# Run a command in the fabrum Linux container with the repository mounted.
#
#   tools/linux/run.sh [options] [--] command...
#
# Options:
#   --xvfb      start Xvfb (X11) and set DISPLAY
#   --weston    start Weston with the headless back end and set WAYLAND_DISPLAY
#   --build     build (or rebuild) the image first
#   --no-prefix do not redirect `zig build` output to .tools/linux-cache/out
#
# With no command, an interactive shell starts.
# Examples:
#   tools/linux/run.sh zig build test
#   tools/linux/run.sh --xvfb zig build test-windows -Dplatform=gtk
set -euo pipefail

image=${FABRUM_LINUX_IMAGE:-fabrum-linux-dev}
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
cache=$root/.tools/linux-cache
display=none
build=0
prefix=1

while [ $# -gt 0 ]; do
    case "$1" in
    --xvfb) display=xvfb ;;
    --weston) display=weston ;;
    --build) build=1 ;;
    --no-prefix) prefix=0 ;;
    --) shift; break ;;
    -*) echo "run.sh: unknown option $1" >&2; exit 2 ;;
    *) break ;;
    esac
    shift
done

if [ "$build" = 1 ] || ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -t "$image" "$here"
fi

# The Playwright install of the container (Linux browsers) stays apart from
# the one of the host: it is mounted over .tools/web-test in the container.
web=$root/.tools/web-test-linux
mkdir -p "$cache/global" "$cache/local" "$cache/out" "$web" "$root/.tools/web-test"

# The container runs as the host user, so files in the mount keep the host
# owner. The session bus needs a passwd entry for that user.
uid=$(id -u)
gid=$(id -g)
passwd=$(mktemp "$cache/passwd.XXXXXX")
trap 'rm -f "$passwd"' EXIT
{
    docker run --rm --entrypoint cat "$image" /etc/passwd
    echo "dev:x:$uid:$gid::/tmp/home:/bin/bash"
} >"$passwd"

if [ $# -eq 0 ]; then
    set -- bash
fi
# keep the Linux install tree apart from the zig-out of the host
if [ "$prefix" = 1 ] && [ "${1:-}" = zig ] && [ "${2:-}" = build ]; then
    set -- "$@" --prefix /work/.tools/linux-cache/out
fi

tty=()
if [ -t 0 ] && [ -t 1 ]; then tty=(-t); fi

# a large /dev/shm: the browsers of the web tests crash with the default 64 MB
docker run --rm -i "${tty[@]}" \
    --shm-size=1g \
    --user "$uid:$gid" \
    -v "$passwd":/etc/passwd:ro \
    -v "$root":/work \
    -v "$web":/work/.tools/web-test \
    -e ZIG_GLOBAL_CACHE_DIR=/work/.tools/linux-cache/global \
    -e ZIG_LOCAL_CACHE_DIR=/work/.tools/linux-cache/local \
    -e FABRUM_DISPLAY="$display" \
    -e FABRUM_VALIDATE_ONLY \
    "$image" /work/tools/linux/entry.sh "$@"
