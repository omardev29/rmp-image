#!/bin/bash
# The image, used the way a person uses it. A new game is made with the framework and then built,
# opened and edited in it, with no network and as a user that is not root:
#
#   bash minimal/verify/image.sh IMAGE FRAMEWORK
#
# FRAMEWORK is a clone of rmp. The X server and the Wayland compositor are in a container of their
# own, and the game reaches them through their socket, as it does on somebody's desktop. ENGINE is
# docker or podman; DISPLAY_ARGS, more options for that container, for a machine behind a proxy.
set -euo pipefail

IMAGE=${1:?usage: image.sh IMAGE FRAMEWORK}
FRAMEWORK=$(cd "${2:?usage: image.sh IMAGE FRAMEWORK}" && pwd)
ENGINE=${ENGINE:-docker}
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
SCREENS=rmp-minimal-screens-$$
trap '"$ENGINE" rm -f "$SCREENS" > /dev/null 2>&1 || true' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
step() { printf '\n== %s ==\n' "$*"; }

# inside [OPTION... --] COMMAND...: in a container that is thrown away, in the game's folder.
inside() {
    local options=()
    if [[ " $* " == *" -- "* ]]; then
        while [ "$1" != -- ]; do options+=("$1"); shift; done
        shift
    fi
    "$ENGINE" run --rm --init --network none --user "$(id -u):$(id -g)" \
        -v "$WORK/game:/work" -v "$HERE:/verify:ro" "${options[@]}" "$IMAGE" "$@"
}

# The markers a game prints when it is started for a number of frames: tests/smoke_test.h of rmp.
opened() {
    local mark
    for mark in "Vendor:   Mesa" RAY_TEST_BOOT_OK RAY_TEST_RENDER_OK "RAY_TEST_DONE_FRAMES rendered=10" RAY_TEST_REPORTS=0; do
        grep -qF "$mark" "$1" || { tail -30 "$1"; fail "the game did not say '$mark'"; }
    done
    grep -E "Renderer:|RAY_TEST_RENDER_OK" "$1"
}

step "A new game"
mkdir -p "$WORK/game" "$WORK/x11" "$WORK/wayland"
chmod 1777 "$WORK/x11" "$WORK/wayland"
"$ENGINE" run --rm --init --network none --user "$(id -u):$(id -g)" \
    -v "$FRAMEWORK:/rmp:ro" -v "$WORK:/new" "$IMAGE" /rmp/rmp new /new/game
sed -i 's/^protocol = .*/protocol = ["x11", "wayland"]/' "$WORK/game/rmp.toml"
grep -q '^protocol = \["x11", "wayland"\]' "$WORK/game/rmp.toml" || fail "no protocol in rmp.toml"

step "What rmp needs is here"
inside ./rmp doctor > "$WORK/doctor.txt" || { cat "$WORK/doctor.txt"; fail "rmp doctor"; }
sed -n '/^Required/,/^$/p' "$WORK/doctor.txt"
! grep -q MISSING "$WORK/doctor.txt" || fail "something a build needs is missing"

step "Debug"
inside ./rmp build > "$WORK/debug.txt" 2>&1 || { tail -40 "$WORK/debug.txt"; fail "the debug build"; }
tail -1 "$WORK/debug.txt"
grep -qF -- "-- [dev] linker: mold" "$WORK/debug.txt" || fail "it was not linked with mold"

step "Release"
inside ./rmp build release > "$WORK/release.txt" 2>&1 || { tail -40 "$WORK/release.txt"; fail "the release"; }
tail -1 "$WORK/release.txt"
! grep -n "CMake Warning" "$WORK/release.txt" || fail "the release was built without something"

step "The screens"
# shellcheck disable=SC2086 # DISPLAY_ARGS is several words
"$ENGINE" run -d --name "$SCREENS" --init ${DISPLAY_ARGS:-} -e XDG_RUNTIME_DIR=/wayland \
    -v "$WORK/x11:/tmp/.X11-unix" -v "$WORK/wayland:/wayland" "$IMAGE" sh -c '
        set -e
        apk add --quiet xvfb weston weston-backend-headless weston-shell-desktop
        umask 0
        Xvfb :9 -screen 0 1280x720x24 -nolisten tcp &
        exec weston --backend=headless --width=1280 --height=720 --socket=wayland-9' > /dev/null
for socket in x11/X9 wayland/wayland-9; do
    while [ ! -S "$WORK/$socket" ]; do
        [ "$("$ENGINE" inspect --format '{{.State.Running}}' "$SCREENS")" = true ] || break
        sleep 1
    done
    [ -S "$WORK/$socket" ] || { "$ENGINE" logs "$SCREENS"; fail "no $socket"; }
done
echo "X11 and Wayland, each at its socket"

step "The game's window on X11"
inside -e DISPLAY=:9 -v "$WORK/x11:/tmp/.X11-unix" -e RAY_TEST_MAX_FRAMES=10 -- \
    ./build/debug/game > "$WORK/x11.txt" 2>&1 || { tail -30 "$WORK/x11.txt"; fail "it ended with $?"; }
opened "$WORK/x11.txt"

step "The game's window on Wayland"
inside -e WAYLAND_DISPLAY=wayland-9 -e XDG_RUNTIME_DIR=/wayland -v "$WORK/wayland:/wayland" \
    -e RAY_TEST_MAX_FRAMES=10 -- \
    ./build/release/game > "$WORK/wayland.txt" 2>&1 || { tail -30 "$WORK/wayland.txt"; fail "it ended with $?"; }
opened "$WORK/wayland.txt"

step "LazyVim, with Alpine's clangd"
printf '\nint broken() { return nobody_wrote_this; }\n' >> "$WORK/game/src/scenes/main_menu.cpp"
inside -- nvim --headless src/scenes/main_menu.cpp '+luafile /verify/clangd.lua' 2>&1 | tee "$WORK/lazyvim.txt"
grep -q "^PASS" "$WORK/lazyvim.txt" || fail "LazyVim"

# The screens' files are root's, with docker.
"$ENGINE" rm -f "$SCREENS" > /dev/null
"$ENGINE" run --rm --network none -v "$WORK:/leftovers" "$IMAGE" find /leftovers -mindepth 1 -delete
rmdir "$WORK"
printf '\nPASS: %s\n' "$IMAGE"
