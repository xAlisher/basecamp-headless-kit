#!/usr/bin/env bash
# selftest-scope.sh — proves the guarantee headless-scope.sh exists for, by reproducing the
# 2026-12-23 failure rather than simulating it:
#
#   1. start a headless gnome-shell inside a scope; it spawns its own ibus-daemon
#   2. KILL the shell -- the daemon is orphaned onto `systemd --user`, exactly as it was
#   3. stop the scope -- the orphan must die anyway
#
# Step 3 is the whole claim. Also asserts the user's real ibus-daemon is never touched,
# because killing that breaks their typing.
#
# Needs gnome-shell and a systemd user session. Skips (exit 0) if either is missing, so it
# is safe to run anywhere. Touches nothing of the user's: private HOME, private bus, its own
# wayland display.
set -u
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
SCOPE=$SELF_DIR/headless-scope.sh
NAME=selftest

command -v gnome-shell >/dev/null 2>&1 || { echo "SKIP: no gnome-shell"; exit 0; }
command -v dbus-run-session >/dev/null 2>&1 || { echo "SKIP: no dbus-run-session"; exit 0; }
systemctl --user show -p Version >/dev/null 2>&1 || { echo "SKIP: no systemd user session"; exit 0; }

# The Wayland socket path must fit in sockaddr_un.sun_path (108 bytes), so the runtime dir
# has to be SHORT -- a scratchpad path blows the limit and mutter dies with
# "socket path ... exceeds 108 bytes". Keep this near the root of a tmpfs/scratch fs.
RT=${SELFTEST_RUNTIME_DIR:-/tmp/bhk-st$$}
HOMEDIR=$RT/home
cleanup() { "$SCOPE" down "$NAME" >/dev/null 2>&1; rm -rf "$RT"; }
trap cleanup EXIT
rm -rf "$RT"; mkdir -p "$HOMEDIR" || exit 1; chmod 700 "$RT"

REAL_IBUS=$(pgrep -f '^/usr/bin/ibus-daemon' | head -1)
echo "user's real ibus-daemon (must survive): ${REAL_IBUS:-none}"

INNER=$RT/inner.sh
cat > "$INNER" <<EOF
#!/bin/bash
exec env -i HOME="$HOMEDIR" PATH=/usr/bin:/bin XDG_RUNTIME_DIR="$RT" \\
     dbus-run-session -- gnome-shell --headless --wayland --no-x11 \\
     --virtual-monitor 1280x800 --wayland-display=wl-$NAME
EOF
chmod +x "$INNER"

"$SCOPE" up "$NAME" -- "$INNER" >/dev/null || { echo "FAIL: scope did not start"; exit 1; }

CG=$(systemctl --user show -p ControlGroup --value "bhk-$NAME.scope")
inscope() { cat "/sys/fs/cgroup$CG/cgroup.procs" 2>/dev/null; }
find_cmd() {
    local p cl
    for p in $(inscope); do
        # `< /proc/$p/cmdline 2>/dev/null` does NOT silence a missing file: redirections are
        # applied left to right, so the open fails before 2>/dev/null is in effect. Short-lived
        # helpers come and go between reading cgroup.procs and reading cmdline, so read it
        # through a command that can have its own stderr closed.
        cl=$(cat "/proc/$p/cmdline" 2>/dev/null | tr '\0' ' ')
        case "$cl" in $1) echo "$p" ;; esac
    done
}

# GNOME Shell spawns ibus a few seconds after the compositor is up; poll rather than guess.
SHELL_PID=""; IBUS_PID=""
for _ in $(seq 1 40); do
    [ -n "$SHELL_PID" ] || SHELL_PID=$(find_cmd '*gnome-shell --headless*' | head -1)
    IBUS_PID=$(find_cmd '*ibus-daemon*' | head -1)
    [ -n "$IBUS_PID" ] && break
    sleep 1
done
[ -n "$IBUS_PID" ] || { echo "SKIP: shell never spawned an ibus-daemon on this system"; exit 0; }
echo "headless shell $SHELL_PID spawned ibus-daemon $IBUS_PID"

kill -9 "$SHELL_PID" 2>/dev/null
sleep 4
if ! kill -0 "$IBUS_PID" 2>/dev/null; then
    echo "SKIP: ibus died with its shell here -- nothing to orphan"; exit 0
fi
echo "ibus $IBUS_PID outlived its shell: ppid=$(awk '{print $4}' "/proc/$IBUS_PID/stat")," \
     "rss=$(( $(ps -o rss= -p "$IBUS_PID" | tr -d ' ') / 1024 ))MB," \
     "cpu=$(ps -o pcpu= -p "$IBUS_PID" | tr -d ' ')%"

"$SCOPE" down "$NAME" >/dev/null
sleep 3

rc=0
if kill -0 "$IBUS_PID" 2>/dev/null; then
    echo "FAIL: orphaned ibus $IBUS_PID survived scope teardown"; rc=1
else
    echo "PASS: orphaned ibus $IBUS_PID killed by scope teardown"
fi
if [ -n "$REAL_IBUS" ]; then
    if kill -0 "$REAL_IBUS" 2>/dev/null; then
        echo "PASS: user's real ibus $REAL_IBUS untouched"
    else
        echo "FAIL: user's real ibus $REAL_IBUS was killed"; rc=1
    fi
fi
exit $rc
