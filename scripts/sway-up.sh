#!/usr/bin/env bash
# sway-up.sh [DIR]: a headless Wayland compositor (sway, 1600x900, no input devices) for
# rendering Basecamp / QML apps without touching the user's display.
# Prints the env to use: XDG_RUNTIME_DIR=<DIR>/xdg WAYLAND_DISPLAY=wayland-1 SWAYSOCK=…
# Idempotent: if a sway already serves DIR, it just prints the env.
set -u
. "$(dirname "$0")/_env.sh"
DIR=${1:-$HEADLESS_ROOT/headless-ui}
SWAY=${SWAY_BIN:-$(ls -d /nix/store/*-sway-unwrapped-1.*/bin/sway 2>/dev/null | head -1)}
[ -x "$SWAY" ] || { echo "no sway: nix build nixpkgs#sway-unwrapped -o <dir>/sway-bin and set SWAY_BIN=<dir>/sway-bin/bin/sway" >&2; exit 1; }
X=$DIR/xdg; mkdir -p "$X"; chmod 700 "$X"
sock() { ls "$X"/sway-ipc.*.sock 2>/dev/null | head -1; }
if [ -z "$(sock)" ] || ! pgrep -f -- "$SWAY -c $DIR/sway.conf" >/dev/null; then
  rm -f "$X"/sway-ipc.*.sock "$X"/wayland-*
  printf 'output HEADLESS-1 resolution 1600x900\ndefault_border none\n# lab / test windows float so --width/resize is respected\nfor_window [title="Logos Responsive Lab"] floating enable\n' > "$DIR/sway.conf"
  # Launch inside a transient systemd user scope when we can, so `headless-scope.sh down
  # sway` reclaims the WHOLE tree -- a compositor spawns helper daemons (portals, gvfs,
  # and on GNOME an ibus-daemon) that outlive it and are unreachable by pid once orphaned.
  # See headless-scope.sh for the incident this prevents. Falls back to the old bare
  # setsid+nohup where there is no systemd user manager (macOS, containers), which still
  # works -- it just leaves nothing to tear the tree down with.
  SCOPE_SH="$(dirname "$0")/headless-scope.sh"
  if [ -x "$SCOPE_SH" ] && command -v systemd-run >/dev/null 2>&1 \
     && systemctl --user show -p Version >/dev/null 2>&1; then
    "$SCOPE_SH" down sway >/dev/null 2>&1
    "$SCOPE_SH" up sway -- env -i HOME="$HOME" PATH=/usr/bin:/bin XDG_RUNTIME_DIR="$X" \
        WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
        "$SWAY" -c "$DIR/sway.conf" >/dev/null || exit 1
  else
    env -i HOME="$HOME" PATH=/usr/bin:/bin XDG_RUNTIME_DIR="$X" WLR_BACKENDS=headless \
        WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman \
        setsid nohup "$SWAY" -c "$DIR/sway.conf" > "$DIR/sway.log" 2>&1 < /dev/null &
  fi
  for i in $(seq 1 50); do [ -n "$(sock)" ] && [ -S "$X/wayland-1" -o -S "$X/wayland-0" ] && break; sleep 0.2; done
fi
WD=$(cd "$X" && ls wayland-? 2>/dev/null | grep -v lock | head -1)
echo "XDG_RUNTIME_DIR=$X WAYLAND_DISPLAY=$WD SWAYSOCK=$(sock)"
