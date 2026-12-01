#!/usr/bin/env bash
# Checks the GTK platform in one display session. Run it inside a session
# that has a D-Bus session bus and a display (see `validate.sh`).
#
#   validate-session.sh <backend> [scale]
#
# backend: x11     Xvfb (start it first: `run.sh --xvfb`), real input from xdotool
#          weston  headless Weston: no input device can be driven
#          sway    headless sway (wlroots): real input from wtype and a
#                  virtual pointer (validate/vptr.c)
# scale:   1 or 2. On X11 it sets GDK_SCALE. On Wayland the compositor
#          output has that scale.
#
# Each check prints PASS, FAIL or SKIP and adds a line to
# $FABRUM_VALIDATE_OUT/<backend>-x<scale>/results.tsv. The exit status is 1
# if a check failed.
set -uo pipefail

backend=${1:?backend: x11, weston or sway}
scale=${2:-1}
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../.." && pwd)
fixture=${FABRUM_FIXTURE:-$root/.tools/linux-cache/out/bin/gtk-validate-fixture}
out=${FABRUM_VALIDATE_OUT:-$root/.tools/validate}/$backend-x$scale
title=fabrum-gtk-validate
log=$out/fixture.log
results=$out/results.tsv
only=${FABRUM_VALIDATE_ONLY:-}   # a list of groups, for example "input ime"

rm -rf "$out"
mkdir -p "$out"
: >"$results"
failures=0
pids=()
cleanup() {
    for pid in "${pids[@]:-}"; do [ -n "$pid" ] && kill "$pid" 2>/dev/null; done
    wait 2>/dev/null
}
trap cleanup EXIT

record() { # record <PASS|FAIL|SKIP> <check> <detail>
    printf '%s\t%s\t%s\n' "$2" "$1" "$3" >>"$results"
    printf '%-4s [%s x%s] %s%s\n' "$1" "$backend" "$scale" "$2" "${3:+ ($3)}"
    [ "$1" = FAIL ] && failures=$((failures + 1))
    return 0
}
check() { # check <name> <command...>: the command prints its detail
    local name=$1 detail
    shift
    detail=$("$@" 2>&1)
    local status=$?
    detail=${detail//$'\n'/ }
    if [ "$status" = 0 ]; then record PASS "$name" "$detail"; else record FAIL "$name" "$detail"; fi
}
skip() { record SKIP "$1" "$2"; }
wanted() { [ -z "$only" ] || [[ " $only " == *" $1 "* ]]; }

# ---- the fixture's state ----------------------------------------------------

state() { grep '^STATE' "$log" | tail -1; }
field() { state | sed -n "s/.* $1=\([^ ]*\).*/\1/p"; }
quoted() { state | sed -n "s/.* $1='\([^']*\)'.*/\1/p"; }
rect() { state | sed -n "s/.* $1=\([-0-9.]*\),\([-0-9.]*\),\([-0-9.]*\),\([-0-9.]*\).*/\1 \2 \3 \4/p"; }
num() { awk -v a="$1" -v b="$3" "BEGIN { exit !(a $2 b) }"; }
wait_for() { # wait_for <seconds> <command...>
    local limit=$1 i
    shift
    for ((i = 0; i < limit * 10; i++)); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}
is_quoted() { [ "$(quoted "$1")" = "$2" ]; }
is_field() { [ "$(field "$1")" = "$2" ]; }
focus_is() { [[ "$(quoted focus)" == $1* ]]; }

# ---- starting the session -----------------------------------------------------

sway_pid=
start_display() {
    case $backend in
    sway)
        cat >"$out/sway.conf" <<CONF
default_border none
output * scale $scale
for_window [title="$title"] floating enable, move position 0 0
CONF
        WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
            sway --config "$out/sway.conf" >"$out/sway.log" 2>&1 &
        pids+=($!)
        local socket
        for _ in $(seq 1 100); do
            socket=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock 2>/dev/null | head -1)
            [ -n "$socket" ] && break
            sleep 0.1
        done
        export SWAYSOCK=$socket
        export WAYLAND_DISPLAY=$(basename "$(ls "$XDG_RUNTIME_DIR"/wayland-* | grep -v lock | head -1)")
        export GDK_BACKEND=wayland
        start_virtual_pointer
        ;;
    weston)
        weston --backend=headless --renderer=pixman --socket=wayland-validate --scale="$scale" \
            --width=1280 --height=800 >"$out/weston.log" 2>&1 &
        pids+=($!)
        wait_for 10 test -S "$XDG_RUNTIME_DIR/wayland-validate" || { echo "Weston did not start"; return 1; }
        export WAYLAND_DISPLAY=wayland-validate
        export GDK_BACKEND=wayland
        wayland-info >"$out/weston-protocols.txt" 2>&1
        ;;
    esac
}

# Headless sway has no input device. `vptr` makes a virtual pointer (the
# wlroots protocol) and takes its commands from a pipe.
start_virtual_pointer() {
    local protocol=$here/validate/wlr-virtual-pointer-unstable-v1.xml size width height
    mkdir -p "$out/vptr"
    wayland-scanner client-header "$protocol" "$out/vptr/wlr-virtual-pointer-unstable-v1-client-protocol.h" &&
        wayland-scanner private-code "$protocol" "$out/vptr/protocol.c" &&
        gcc -Wall -I"$out/vptr" -o "$out/vptr/vptr" "$here/validate/vptr.c" "$out/vptr/protocol.c" -lwayland-client || return 1
    size=$(swaymsg -t get_outputs -r | python3 -c 'import json, sys; r = json.load(sys.stdin)[0]["rect"]; print(r["width"], r["height"])')
    read -r width height <<<"$size"
    mkfifo "$out/vptr/commands"
    exec 9<>"$out/vptr/commands"
    "$out/vptr/vptr" "$width" "$height" <"$out/vptr/commands" >"$out/vptr/log" 2>&1 &
    pids+=($!)
    wait_for 10 grep -q ready "$out/vptr/log" || { echo "vptr did not start"; cat "$out/vptr/log"; return 1; }
}

# ---- input drivers: x11 (xdotool) and sway (wtype, swaymsg) -------------------
# Positions are in window points, from the top left of the window.

win_id=
point() { # point <x> <y>: the pixel position for a point of the content
    local content cx cy
    content=$(quoted content_unused)
    read -r cx cy _ < <(state | sed -n 's/.* content=\([-0-9.]*\),\([-0-9.]*\),.*/\1 \2/p')
    case $backend in
    x11) awk -v x="$1" -v y="$2" -v cx="$cx" -v cy="$cy" -v s="$scale" 'BEGIN { printf "%d %d", (x + cx) * s, (y + cy) * s }' ;;
    *) awk -v x="$1" -v y="$2" -v cx="$cx" -v cy="$cy" 'BEGIN { printf "%d %d", x + cx, y + cy }' ;;
    esac
}
mouse_to() {
    read -r px py < <(point "$1" "$2")
    case $backend in
    x11) xdotool mousemove --window "$win_id" "$px" "$py" ;;
    sway) echo "move $px $py" >&9 ;;
    esac
}
mouse_down() { case $backend in x11) xdotool mousedown 1 ;; sway) echo down >&9 ;; esac; }
mouse_up() { case $backend in x11) xdotool mouseup 1 ;; sway) echo up >&9 ;; esac; }
click_at() { mouse_to "$1" "$2"; sleep 0.15; mouse_down; sleep 0.1; mouse_up; sleep 0.15; }
wheel_down() { case $backend in x11) xdotool click 5 ;; sway) echo "wheel 1" >&9 ;; esac; }
# wtype makes a virtual keyboard for each call. The seat sends the window a
# leave and an enter for it, so a call starts with a pause (-s 300) that lets
# GTK see the keymap, and a pre-edit does not live from one call to the next.
key() { case $backend in x11) xdotool key "$1" ;; sway) wtype -s 300 -k "$1"; sleep 0.2 ;; esac; }
type_text() { case $backend in x11) xdotool type --delay 80 "$1" ;; sway) wtype -s 300 -d 80 "$1"; sleep 0.2 ;; esac; }
# type_seq text:abc key:Name pause:MS ... : one keyboard session
type_seq() {
    local item args=()
    case $backend in
    x11)
        for item in "$@"; do
            case $item in
            text:*) xdotool type --delay 80 "${item#text:}" ;;
            key:*) xdotool key "${item#key:}" ;;
            pause:*) sleep "$(awk -v ms="${item#pause:}" 'BEGIN { print ms / 1000 }')" ;;
            esac
        done
        ;;
    sway)
        args=(-s 300)
        for item in "$@"; do
            case $item in
            text:*) args+=(-d 80 "${item#text:}") ;;
            key:*) args+=(-k "${item#key:}") ;;
            pause:*) args+=(-s "${item#pause:}") ;;
            esac
        done
        wtype "${args[@]}"
        ;;
    esac
}
center() { # center <key>: the middle of a control
    local x y w h
    read -r x y w h < <(rect "$1")
    awk -v x="$x" -v y="$y" -v w="$w" -v h="$h" 'BEGIN { printf "%.1f %.1f", x + w / 2, y + h / 2 }'
}
click_on() { read -r cx cy < <(center "$1"); click_at "$cx" "$cy"; }

# ---- the app --------------------------------------------------------------------

start_fixture() {
    : >"$log"
    FABRUM_FIXTURE_SNAPSHOT=$out/snapshot.png "$fixture" >>"$log" 2>&1 &
    fixture_pid=$!
    pids+=($fixture_pid)
    wait_for 30 grep -q 'row11=' "$log" || { echo "the fixture did not start"; cat "$log"; return 1; }
    sleep 0.5
    if [ "$backend" = x11 ]; then
        win_id=$(xdotool search --sync --name "$title" | head -1)
        xdotool windowfocus "$win_id" 2>/dev/null
    fi
}

# ---- the checks -------------------------------------------------------------------

check_layout() {
    local x y w h
    read -r x y w h < <(rect narrow)
    num "$w" "<=" 120.5 || { echo "a non-wrapping label is $w wide in a 120 wide frame"; return 1; }
    [ "$(field ellipsized | head -1)" = 1 ] || { echo "the narrow label is not cut with an ellipsis"; return 1; }
    echo "width $w, ellipsized"
}
check_wrapped_label() {
    local x y w h
    read -r x y w h < <(rect wrapped)
    num "$h" "<=" 34.5 || { echo "a wrapping label is $h high in a 34 high frame"; return 1; }
    echo "height $h"
}
check_fonts() {
    local a b
    a=$(quoted font_button)
    b=$(quoted font_plain)
    [ -n "$a" ] && [ "$a" = "$b" ] || { echo "button font '$a', label font '$b'"; return 1; }
    echo "$a"
}
check_scale() {
    local s ds
    s=$(field scale)
    ds=$(field draw_scale)
    [ "$s" = "$scale" ] || { echo "the window scale is $s, not $scale"; return 1; }
    echo "window scale $s (canvas surface scale $ds: GSK replays the drawing at the window scale)"
}
check_snapshot_size() {
    local cw ch w h
    read -r _ _ cw ch < <(state | sed -n 's/.* content=\([-0-9.]*\),\([-0-9.]*\),\([-0-9.]*\),\([-0-9.]*\).*/\1 \2 \3 \4/p')
    wait_for 10 test -s "$out/snapshot.png" || { echo "no snapshot"; return 1; }
    read -r w h < <("$here/validate/png_info.py" size "$out/snapshot.png")
    [ "$w" = "$(awk -v a="$cw" -v s="$scale" 'BEGIN { printf "%d", a * s }')" ] && [ "$h" = "$(awk -v a="$ch" -v s="$scale" 'BEGIN { printf "%d", a * s }')" ] ||
        { echo "snapshot is ${w}x$h for a ${cw}x$ch window at scale $scale"; return 1; }
    echo "${w}x$h"
}
check_alignment() {
    # On a scaled display the native entry and the drawn editor have their
    # left borders in the same pixel column, and the drawn border is as thin
    # as the native one: drawn content is rendered at the window scale, not
    # scaled up from 1x.
    [ "$backend" = x11 ] || { echo "x11 only"; return 0; }
    xwd -root -silent >"$out/screen.xwd" && "$here/validate/png_info.py" xwd "$out/screen.xwd" "$out/screen.png" || return 1
    local ex ey ew eh bx by bw bh
    read -r ex ey ew eh < <(rect entry)
    read -r bx by bw bh < <(rect editor_box)
    local row_a row_b x0 a b wa wb
    # a row near the top of each box, above the text
    row_a=$(awk -v y="$ey" -v s="$scale" 'BEGIN { printf "%d", (y + 7) * s }')
    row_b=$(awk -v y="$by" -v s="$scale" 'BEGIN { printf "%d", (y + 7) * s }')
    x0=$(awk -v x="$ex" -v s="$scale" 'BEGIN { printf "%d", (x - 8) * s }')
    read -r a wa < <("$here/validate/png_info.py" run "$out/screen.png" "$row_a" "$x0" $((x0 + 40 * scale)) $((8 * scale)))
    read -r b wb < <("$here/validate/png_info.py" run "$out/screen.png" "$row_b" "$x0" $((x0 + 40 * scale)) $((8 * scale)))
    [ "$a" -ge 0 ] && [ "$b" -ge 0 ] && [ $((a - b)) -le 1 ] && [ $((b - a)) -le 1 ] || { echo "entry edge at pixel $a, drawn edge at $b"; return 1; }
    [ $((wb - wa)) -le 2 ] && [ $((wa - wb)) -le 2 ] || { echo "the drawn border is $wb pixels wide, the native one $wa"; return 1; }
    echo "edge at pixel $a (native) and $b (drawn); border $wa and $wb pixels wide"
}
check_click() {
    click_on button
    wait_for 5 is_field clicks 1 || { echo "clicks=$(field clicks)"; return 1; }
}
check_type() {
    click_on entry
    wait_for 5 focus_is GtkEntry || { echo "focus '$(quoted focus)'"; return 1; }
    type_text hello
    wait_for 5 is_quoted text hello || { echo "text='$(quoted text)'"; return 1; }
    echo "text 'hello'"
}
check_tab() {
    key Tab
    wait_for 5 focus_is GtkScale || { echo "after Tab from the entry: '$(quoted focus)'"; return 1; }
    key Tab
    wait_for 5 focus_is GtkButton || { echo "second Tab: '$(quoted focus)'"; return 1; }
    key Tab
    wait_for 5 focus_is canvas || { echo "third Tab: '$(quoted focus)'"; return 1; }
    echo "entry, slider, button, canvas"
}
check_drawn_typing() {
    click_on editor_box
    wait_for 5 focus_is canvas || { echo "focus '$(quoted focus)'"; return 1; }
    type_text abc
    wait_for 5 is_quoted editor abc || { echo "editor='$(quoted editor)'"; return 1; }
    key BackSpace
    wait_for 5 is_quoted editor ab || { echo "after Backspace editor='$(quoted editor)'"; return 1; }
    echo "typed 'abc', Backspace left 'ab'"
}
row0_moved_above() { [ "$(rect row0 | cut -d' ' -f2 | awk -v b="$1" '{ print ($1 < b - 10) }')" = 1 ]; }
slider_in_range() { [ "$(field slider_value | awk '{ print ($1 > 0.6 && $1 < 0.9) }')" = 1 ]; }
check_wheel() {
    local before after x y w h
    read -r _ before _ _ < <(rect row0)
    read -r x y w h < <(rect scroll)
    mouse_to "$(awk -v x="$x" -v w="$w" 'BEGIN { print x + w / 2 }')" "$(awk -v y="$y" -v h="$h" 'BEGIN { print y + h / 2 }')"
    sleep 0.2
    for _ in 1 2 3; do wheel_down; sleep 0.15; done
    wait_for 5 row0_moved_above "$before" || {
        read -r _ after _ _ < <(rect row0)
        echo "the first row stayed at $before ($after)"
        return 1
    }
    read -r _ after _ _ < <(rect row0)
    echo "first row moved from $before to $after"
}
check_slider() {
    local x y w h
    read -r x y w h < <(rect slider)
    mouse_to "$(awk -v x="$x" 'BEGIN { print x + 11 }')" "$(awk -v y="$y" -v h="$h" 'BEGIN { print y + h / 2 }')"
    sleep 0.2
    mouse_down
    sleep 0.2
    for f in 0.2 0.4 0.6 0.75; do
        mouse_to "$(awk -v x="$x" -v w="$w" -v f="$f" 'BEGIN { print x + 11 + (w - 22) * f }')" "$(awk -v y="$y" -v h="$h" 'BEGIN { print y + h / 2 }')"
        sleep 0.15
    done
    mouse_up
    wait_for 5 slider_in_range || { echo "slider=$(field slider_value)"; return 1; }
    echo "slider=$(field slider_value)"
}

check_atspi() {
    python3 -I "$here/validate/atspi_dump.py" "$title" "$out/atspi.txt" \
        "push button:Press me" "push button:Next" "label:Label text" "slider:" "text:" "scroll pane:" ||
        { cat "$out/atspi.txt" 2>/dev/null; return 1; }
    echo "tree in atspi.txt"
}

# ---- drawn content in AT-SPI -------------------------------------------------------
# A second program (`test/gtk_a11y_fixture.zig`) has drawn widgets. The first
# query of the AT-SPI client turns its tree on, and `atspi_drawn.py` reads it
# again until it has the nodes. The `STATE` lines of the program say what a
# node's action did.

a11y_fixture=${FABRUM_A11Y_FIXTURE:-$root/.tools/linux-cache/out/bin/gtk-a11y-fixture}
a11y_title=fabrum-gtk-a11y
alog=$out/a11y-fixture.log
atspi() { python3 -I "$here/validate/atspi_drawn.py" "$a11y_title" "$out/atspi-drawn.txt" "$@"; }
a_state() { grep '^STATE' "$alog" | tail -1; }
a_field() { a_state | sed -n "s/.* $1=\([^ ]*\).*/\1/p"; }
a_is() { [ "$(a_field "$1")" = "$2" ]; }

start_a11y_fixture() {
    : >"$alog"
    "$a11y_fixture" >>"$alog" 2>&1 &
    a11y_pid=$!
    pids+=($a11y_pid)
    wait_for 30 grep -q '^STATE' "$alog" || { echo "the accessibility fixture did not start"; cat "$alog"; return 1; }
    sleep 0.5
}

check_drawn_tree() {
    atspi tree || { cat "$out/atspi-drawn.txt" 2>/dev/null; return 1; }
    echo "tree in atspi-drawn.txt"
}
check_drawn_press() {
    atspi do "push button:Press" press || return 1
    wait_for 5 a_is clicks 1 || { echo "clicks=$(a_field clicks)"; return 1; }
    echo "clicks=1"
}
check_drawn_checkbox() {
    atspi do "check box:I agree" press || return 1
    wait_for 5 a_is agree 1 || { echo "agree=$(a_field agree)"; return 1; }
    wait_for 5 atspi state "check box:I agree" checked || { echo "the check box is not checked"; return 1; }
    echo "agree=1, checked"
}
check_drawn_slider() {
    atspi setvalue "slider:Volume" 0.8 || return 1
    wait_for 5 a_is volume 0.80 || { echo "volume=$(a_field volume)"; return 1; }
    echo "volume=0.80"
}
check_drawn_focus() {
    atspi do "push button:Press" focus || return 1
    wait_for 5 atspi state "push button:Press" focused || { echo "the button is not focused"; return 1; }
    echo "the button has the focused state"
}
check_drawn_link() {
    atspi do "link:the docs" press || return 1
    wait_for 5 a_is links 1 || { echo "links=$(a_field links)"; return 1; }
    echo "links=1"
}

# `fabrum_gtk_damage_layer` redraws a whole layer. The fixture counts the
# canvas draws and their time, so a pathological cost shows up here.
check_draw_cost() {
    local draws us
    draws=$(field draws)
    us=$(field draw_us)
    [ "${draws:-0}" -gt 0 ] || { echo "no canvas draw was counted"; return 1; }
    awk -v d="$draws" -v u="$us" 'BEGIN { printf "%d draws, %.2f ms each", d, u / d / 1000; exit !(u / d / 1000 < 40) }'
}

# ---- input method (ibus with the test engine) --------------------------------------

# The keys go in one call and the checks watch the app while it runs: the
# pauses are long enough for each state to be seen.
check_ime_entry() {
    click_on entry
    wait_for 5 focus_is GtkEntry || { echo "focus '$(quoted focus)'"; return 1; }
    type_seq text:ni pause:2500 key:space &
    local keys=$!
    wait_for 8 is_field entry_composing 1 || { echo "the entry shows no pre-edit"; wait "$keys"; return 1; }
    is_quoted text "" || { echo "the model changed during the pre-edit: '$(quoted text)'"; wait "$keys"; return 1; }
    wait "$keys"
    wait_for 5 is_quoted text 日本 || { echo "text='$(quoted text)'"; return 1; }
    wait_for 5 is_field entry_composing 0 || { echo "the composition did not end"; return 1; }
    echo "pre-edit held the model; commit gave '日本'"
}
check_ime_drawn() {
    click_on editor_box
    wait_for 5 focus_is canvas || { echo "focus '$(quoted focus)'"; return 1; }
    type_seq text:ka pause:2500 key:space pause:2500 text:x pause:2500 key:Escape &
    local keys=$!
    wait_for 8 is_quoted preedit KA || { echo "preedit='$(quoted preedit)'"; wait "$keys"; return 1; }
    is_quoted editor "" || { echo "the pre-edit went into the text: '$(quoted editor)'"; wait "$keys"; return 1; }
    wait_for 8 is_quoted editor 日本 || { echo "editor='$(quoted editor)'"; wait "$keys"; return 1; }
    is_quoted preedit "" || { echo "the pre-edit stayed after the commit"; wait "$keys"; return 1; }
    wait_for 8 is_quoted preedit X || { echo "preedit='$(quoted preedit)'"; wait "$keys"; return 1; }
    wait_for 8 is_quoted preedit "" || { echo "Escape did not cancel the pre-edit"; wait "$keys"; return 1; }
    wait "$keys"
    is_quoted editor 日本 || { echo "the cancelled pre-edit changed the text: '$(quoted editor)'"; return 1; }
    echo "pre-edit shown apart, commit gave '日本', Escape cancelled"
}
run_ime() {
    kill "$fixture_pid" 2>/dev/null
    wait "$fixture_pid" 2>/dev/null
    ibus-daemon --daemonize --panel disable --replace >"$out/ibus-daemon.log" 2>&1
    python3 "$here/validate/ibus_engine.py" "$out/ibus-ready" >"$out/ibus-engine.log" 2>&1 &
    pids+=($!)
    if ! wait_for 15 test -e "$out/ibus-ready"; then
        record FAIL "ime: ibus test engine" "did not start; see ibus-engine.log"
        return
    fi
    GTK_IM_MODULE=ibus start_fixture || { record FAIL "ime: start" "the fixture did not start"; return; }
    check "ime: native entry shows a pre-edit and commits" check_ime_entry
    check "ime: drawn editor shows a pre-edit and commits" check_ime_drawn
}

# ---- run ----------------------------------------------------------------------------

if [ "$backend" != x11 ]; then start_display || exit 1; fi
if [ "$backend" = x11 ]; then export GDK_SCALE=$scale; fi
export GTK_A11Y=atspi

start_fixture || { record FAIL start "the fixture did not start"; exit 1; }

wanted layout && {
    check "layout: a long label is cut in its frame" check_layout
    check "layout: a wrapping label stays in its frame" check_wrapped_label
    check "layout: label font equals button font" check_fonts
}
wanted scale && {
    check "scale: window and canvas scale" check_scale
    check "scale: snapshot size" check_snapshot_size
    if [ "$backend" = x11 ]; then check "scale: native and drawn controls line up" check_alignment
    else skip "scale: native and drawn controls line up" "screen capture is done on X11 only"; fi
}
wanted atspi && check "atspi: roles and names of the controls" check_atspi
if wanted input; then
    if [ "$backend" = weston ]; then
        for name in "click a button" "type in a text field" "Tab moves focus between controls" "type in the drawn editor" "wheel scrolls the scroll view" "drag the slider"; do
            skip "input: $name" "headless Weston 13 has no wl_seat and no virtual input protocol (weston-protocols.txt)"
        done
    else
        check "input: click a button" check_click
        check "input: type in a text field" check_type
        check "input: Tab moves focus between controls" check_tab
        check "input: type in the drawn editor" check_drawn_typing
        check "input: wheel scrolls the scroll view" check_wheel
        check "input: drag the slider" check_slider
    fi
fi

wanted perf && check "perf: a whole-layer redraw is cheap" check_draw_cost

if wanted ime; then
    if [ "$backend" = weston ]; then
        skip "ime: native entry shows a pre-edit and commits" "headless Weston 13 has no wl_seat, so nothing can type"
        skip "ime: drawn editor shows a pre-edit and commits" "headless Weston 13 has no wl_seat, so nothing can type"
    else
        run_ime
    fi
fi

# last: its window takes the X focus from the fixture of the other checks
if wanted drawn; then
    if start_a11y_fixture; then
        check "drawn: tree has roles, names, interfaces, text and rows" check_drawn_tree
        check "drawn: press a button with doAction" check_drawn_press
        check "drawn: press a check box with doAction" check_drawn_checkbox
        check "drawn: set a slider through the Value interface" check_drawn_slider
        check "drawn: press a link of rich text with doAction" check_drawn_link
        if atspi active >/dev/null 2>&1; then
            check "drawn: focus a button with its focus action" check_drawn_focus
        else
            # GTK reports a focused node only while its window is active
            atspi do "push button:Press" focus >/dev/null 2>&1 && skip "drawn: focus a button with its focus action" "the window is not active on this compositor; doAction focus worked" ||
                record FAIL "drawn: focus a button with its focus action" "doAction focus failed"
        fi
    else
        record FAIL "drawn: start" "the accessibility fixture did not start"
    fi
    # its window must not take the input of the checks that follow
    kill "${a11y_pid:-}" 2>/dev/null
    wait "${a11y_pid:-}" 2>/dev/null
fi

echo
echo "$((failures)) failed; results in $results"
[ "$failures" = 0 ]
