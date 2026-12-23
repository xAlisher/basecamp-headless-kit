#!/usr/bin/env bash
# headless-scope.sh — run a headless compositor (or any headless GUI command) inside a
# transient systemd user scope, so ONE command tears down the whole process tree.
#
# Why this exists
# ---------------
# A compositor spawns helper daemons you never asked for. GNOME Shell, for instance,
# unconditionally launches its own input-method daemon:
#
#     libshell-14.so, ibusManager._spawn():
#         const cmdLine = ['ibus-daemon', '--panel', 'disable', ...extraArgs];
#
# It spawns it with DO_NOT_REAP_CHILD and never reaps it. Kill or crash the shell and that
# ibus-daemon is reparented to `systemd --user` and keeps running -- and with no compositor
# left to talk to it spins at ~100% CPU and leaks ~500 MB/min, forever.
#
# On 2026-12-23 three ad-hoc `gnome-shell --headless ... &` runs on Wild leaked three of
# them. Nineteen minutes later they held 20 GB, the box was 28/30 GB into swap, and earlyoom
# started SIGTERM-ing the highest-badness process it could find -- which is always the
# browser. "Aw, Snap! Error code 15" is exactly that SIGTERM. The compositor was long gone;
# only its orphans were left.
#
# `kill $SHELL_PID` cannot fix this: by the time you kill it, the daemon is no longer its
# child. `pkill -f ibus-daemon` would kill the user's REAL input method and break their
# typing. The only thing that reliably gets the whole tree is a cgroup -- and a process
# reparented to `systemd --user` does NOT leave the cgroup it was forked into. So: put the
# compositor in a scope, stop the scope, everything in it dies, orphans included.
#
# Usage
# -----
#   headless-scope.sh up   <name> -- <cmd> [args...]   start detached in scope bhk-<name>
#   headless-scope.sh down <name>                      stop it; kills the ENTIRE tree
#   headless-scope.sh ps   <name>                      list every process in the scope
#   headless-scope.sh list                             live kit scopes
#   headless-scope.sh down-all                         stop every kit scope
#
# `up` returns as soon as the scope exists; it does not wait for the command. The caller's
# environment is inherited as-is (a scope forks from the caller, unlike a transient service),
# so WAYLAND_DISPLAY / XDG_RUNTIME_DIR / DBUS_SESSION_BUS_ADDRESS carry through unchanged.
#
# Names are namespaced `bhk-` so `down-all` can never touch a scope this kit did not create.
set -u

PREFIX=bhk-
SELF=$(basename "$0")

die() { echo "$SELF: $*" >&2; exit 1; }

# A scope unit name must be a valid systemd unit name; keep it to a safe charset so a
# caller-supplied name can never inject unit syntax or shell metacharacters.
#
# Validation lives in its OWN function, called from the main shell. Do not fold it back into
# unit_for: that is used as `unit=$(unit_for "$x")`, and a `die` inside a command substitution
# only exits the SUBSHELL -- the script sails on with an empty unit name and systemd answers
# with a baffling "Failed to mangle name: Invalid argument".
check_name() {
    case "${1:-}" in
        ''|*[!A-Za-z0-9_-]*) die "bad scope name '${1:-}': use [A-Za-z0-9_-]+ only" ;;
    esac
}

unit_for() { printf '%s%s.scope' "$PREFIX" "$1"; }

have_systemd_run() {
    command -v systemd-run >/dev/null 2>&1 || die "systemd-run not found; this wrapper needs a systemd user session"
    # ORDER MATTERS, and getting it backwards fails in a way that reads like a systemd bug.
    # `systemd-run --user` has to reach the LOGIN session's user manager over the real user
    # bus, while the compositor underneath usually wants a PRIVATE bus. So the scope goes on
    # the outside and the private bus on the inside:
    #
    #     OK:  headless-scope.sh up ui -- env -i ... dbus-run-session -- gnome-shell --headless ...
    #     NO:  env -i ... dbus-run-session -- headless-scope.sh up ui -- gnome-shell --headless ...
    #
    # The second form hands systemctl the private bus, which has no systemd1 on it, and every
    # call dies with "Failed to retrieve unit state". Catch it here and say so.
    if ! systemctl --user show -p Version >/dev/null 2>&1; then
        die "cannot reach the systemd user manager over DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-unset}.
  Run this wrapper in the LOGIN session's environment and put any private bus INSIDE it:
    $SELF up <name> -- env -i ... dbus-run-session -- <compositor> ...
  (not: dbus-run-session -- $SELF up ...)"
    fi
}

cmd_up() {
    local name=$1; shift
    check_name "$name"
    [ "${1:-}" = "--" ] && shift
    [ $# -gt 0 ] || die "up: no command given (use: up <name> -- <cmd> ...)"
    have_systemd_run
    local unit; unit=$(unit_for "$name")

    if systemctl --user is-active --quiet "$unit"; then
        die "scope $unit is already running (stop it first: $SELF down $name)"
    fi

    # Detached on purpose. The foreground form of `systemd-run --scope` blocks until EVERY
    # process in the scope has exited, which for a compositor means forever -- and that is
    # precisely the blocking that pushed the original author to use a bare `&` and lose the
    # tree. setsid + redirect so the scope outlives this shell and holds no tty.
    setsid systemd-run --user --scope --quiet --unit="$unit" "$@" \
        >/dev/null 2>&1 </dev/null &

    # Wait for the unit to actually appear, so a caller that immediately runs `down` or `ps`
    # does not race the scope into existence.
    local i
    for i in $(seq 1 50); do
        systemctl --user is-active --quiet "$unit" && { echo "$unit"; return 0; }
        sleep 0.1
    done
    die "scope $unit did not come up within 5s"
}

cmd_down() {
    local name=$1
    check_name "$name"
    local unit; unit=$(unit_for "$name")
    if ! systemctl --user is-active --quiet "$unit"; then
        echo "$unit not running"
        return 0
    fi
    # `systemctl stop` on a scope SIGTERMs every process in its cgroup, then SIGKILLs what
    # is left after the stop timeout. That is the whole point: orphans included.
    systemctl --user stop "$unit" 2>/dev/null
    local i
    for i in $(seq 1 50); do
        systemctl --user is-active --quiet "$unit" || { echo "$unit stopped"; return 0; }
        sleep 0.1
    done
    die "scope $unit did not stop within 5s"
}

cmd_ps() {
    local name=$1
    check_name "$name"
    local unit; unit=$(unit_for "$name")
    systemctl --user is-active --quiet "$unit" || { echo "$unit not running"; return 0; }
    # Read the cgroup's own process list rather than parsing `systemctl status`, so orphans
    # that reparented away from the original command still show up -- they are what we care
    # about, and they are still cgroup members.
    local cg
    cg=$(systemctl --user show -p ControlGroup --value "$unit" 2>/dev/null)
    local procs=/sys/fs/cgroup$cg/cgroup.procs
    [ -r "$procs" ] || { echo "cannot read $procs"; return 1; }
    printf '%-8s %-6s %-9s %s\n' PID RSS_MB CPU% COMMAND
    local p rss pcpu args
    while read -r p; do
        [ -n "$p" ] || continue
        read -r rss pcpu args < <(ps -o rss=,pcpu=,args= -p "$p" 2>/dev/null)
        [ -n "${rss:-}" ] || continue
        printf '%-8s %-6s %-9s %s\n' "$p" "$(( rss / 1024 ))" "$pcpu" "$args"
    done < "$procs"
}

cmd_list() {
    systemctl --user list-units --type=scope --no-legend --plain "${PREFIX}*.scope" 2>/dev/null \
        | awk '{print $1, $3"/"$4}'
}

cmd_down_all() {
    local u
    # Only units carrying this kit's prefix, so a stray scope of the user's is never caught.
    for u in $(systemctl --user list-units --type=scope --no-legend --plain "${PREFIX}*.scope" 2>/dev/null | awk '{print $1}'); do
        echo "stopping $u"
        systemctl --user stop "$u" 2>/dev/null
    done
}

case "${1:-}" in
    up)       shift; [ $# -ge 1 ] || die "up: need a name"; cmd_up "$@" ;;
    down)     shift; [ $# -eq 1 ] || die "down: need exactly a name"; cmd_down "$1" ;;
    ps)       shift; [ $# -eq 1 ] || die "ps: need exactly a name"; cmd_ps "$1" ;;
    list)     cmd_list ;;
    down-all) cmd_down_all ;;
    ''|-h|--help|help)
        sed -n '/^# Usage/,/^# Names are/p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *) die "unknown subcommand '$1' (try: up, down, ps, list, down-all)" ;;
esac
