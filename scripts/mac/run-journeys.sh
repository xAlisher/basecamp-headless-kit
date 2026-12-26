#!/usr/bin/env bash
# run-journeys.sh <journeys-dir | one.journey> [out-dir]: run every *.journey (or just the one) in a fresh, isolated
# test Basecamp (one at a time), then print a pass/fail table. Each journey may start with header comments:
#   # profile: <dir>      a user dir to copy as the starting profile (relative to the journeys dir), or "fresh"
#   # size: <W> <H>       window size before the first step (default 1280 800)
# Uses bc-run-mac.sh (BIN, ENV and the rest come from the environment / the kit config), RUN=jr-<journey>,
# PORT from JOURNEY_PORT (default 3850). Exit 0 only if every journey passed.
#   REPEAT=<n>          run each journey n times, each in a fresh copy (results in <out-dir>/run-1, run-2 …). Passing
#                       only some of the time is reported as FLAKY and counts as a failure.
#   JOURNEY_LIMIT=<s>   stop a journey after s seconds and report TIMEOUT: no verdict about the app, look at the
#                       computer's load or for a hang (default 0: no limit)
#   EXPECT_FAIL=1       prove that a new journey can fail: point BIN / PROFILE at the version WITHOUT the change. Exit 0
#                       only if every journey fails there, in a check. Not starting, a timeout or a lost app prove nothing.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../_env.sh"
WHAT=${1:?usage: run-journeys.sh <journeys-dir | one.journey> [out-dir]}
OUT=${2:-$HEADLESS_ROOT/journey-results}; mkdir -p "$OUT"
REPEAT=${REPEAT:-1} LIMIT=${JOURNEY_LIMIT:-0} PROVE=${EXPECT_FAIL:-0}
case "$REPEAT" in ''|*[!0-9]*|0) echo "run-journeys.sh: REPEAT must be a whole number from 1" >&2; exit 2 ;; esac
case "$LIMIT" in ''|*[!0-9]*) echo "run-journeys.sh: JOURNEY_LIMIT must be whole seconds" >&2; exit 2 ;; esac
if [ -f "$WHAT" ]; then JD=$(cd "$(dirname "$WHAT")" && pwd); list=("$JD/$(basename "$WHAT")")
else JD=$(cd "$WHAT" && pwd) || exit 2; list=("$JD"/*.journey); fi
export PORT=${JOURNEY_PORT:-3850} QML_INSPECTOR_PORT=${JOURNEY_PORT:-3850}

# play <journey> <out>: journey.mjs under the time limit; 124 = the limit ran out (macOS has no `timeout`).
play() {
  node "$HERE/../journey.mjs" "$1" --out "$2" --run "$RUN" > "$2/$name.log" 2>&1 &
  local pid=$! t0=$SECONDS
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$LIMIT" -gt 0 ] && [ $((SECONDS - t0)) -ge "$LIMIT" ]; then
      kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; return 124
    fi
    sleep 0.2
  done
  wait "$pid"
}

# once <journey> <out>: one fresh run. Sets verdict (PASS FAIL TIMEOUT), checked (1 = a check or a QML error decided it),
# secs and why.
once() {
  local j=$1 out=$2 rc qerr
  verdict=FAIL checked=0 secs="" why=""
  mkdir -p "$out"
  /bin/bash "$HERE/bc-run-mac.sh" stop > /dev/null 2>&1
  if ! /bin/bash "$HERE/bc-run-mac.sh" start > "$out/$name.start.log" 2>&1; then
    why="(did not start: $out/$name.start.log)"; return
  fi
  sleep 3
  /bin/bash "$HERE/resize-mac.sh" "$RUN" $size > /dev/null 2>&1
  play "$j" "$out"; rc=$?
  # QML errors during the journey count as a failure too.
  qerr=$(grep -cE "Failed to (compile|load)|\.qml:[0-9]+.*(Error|TypeError|ReferenceError)|is not a type" "$HEADLESS_ROOT/headless-ui-runs/$RUN/run.log" 2>/dev/null)
  /bin/bash "$HERE/bc-run-mac.sh" stop > /dev/null 2>&1
  if [ $rc -eq 124 ]; then verdict=TIMEOUT; why="no result within $LIMIT s: $out/$name.log"; return; fi
  secs=$(tail -1 "$out/$name.log" | sed -n 's/.* in \([0-9.]*\) s$/\1/p')
  if [ $rc -eq 0 ] && [ "${qerr:-0}" = 0 ]; then verdict=PASS checked=1; return; fi
  why=$(grep -m1 -A1 '^FAIL' "$out/$name.log" | tail -1 | sed 's/^ *//' | cut -c1-160)
  if [ -z "$secs" ]; then why="the driver stopped without a result: $out/$name.log"
  else
    case "$why" in *"Cannot connect to inspector"*|*"Connection closed"*|*": Timeout: "*) ;; *) checked=1 ;; esac
  fi
  [ "${qerr:-0}" != 0 ] && { checked=1; why="$why${why:+; }$qerr QML error line(s) in run.log"; }
}

fails=0; rows=()
for j in "${list[@]}"; do
  [ -f "$j" ] || continue
  name=$(basename "$j" .journey)
  prof=$(sed -n 's/^# *profile: *//p' "$j" | head -1)
  size=$(sed -n 's/^# *size: *//p' "$j" | head -1); [ -n "$size" ] || size="1280 800"
  export RUN="jr-$name"
  case "$prof" in ""|fresh) unset PROFILE ;; /*) export PROFILE=$prof ;; *) export PROFILE=$JD/$prof ;; esac
  passed=0 failed=0 timeouts=0 unproved=0 first="" lost=""
  i=1
  while [ $i -le "$REPEAT" ]; do
    dir=$OUT; [ "$REPEAT" -gt 1 ] && dir=$OUT/run-$i
    once "$j" "$dir"
    case $verdict in PASS) passed=$((passed + 1)) ;; TIMEOUT) timeouts=$((timeouts + 1)) ;; *) failed=$((failed + 1)) ;; esac
    [ $verdict != PASS ] && [ -z "$first" ] && first=$why
    if [ $verdict = PASS ] || [ $checked = 0 ]; then unproved=$((unproved + 1)); [ -n "$lost" ] || lost=${why:-it passes without the change}; fi
    i=$((i + 1))
  done
  of=""; [ "$REPEAT" -gt 1 ] && of="  $passed/$REPEAT passed"
  if [ "$PROVE" = 1 ]; then
    if [ $unproved -eq 0 ]; then rows+=("PROVED  $name  fails here: $first")
    else fails=$((fails + 1)); rows+=("NOT PROVED  $name  $lost"); fi
  elif [ $passed -eq "$REPEAT" ]; then rows+=("PASS  $name  ${secs}s$of")
  else
    fails=$((fails + 1))
    if [ $passed -gt 0 ]; then rows+=("FLAKY  $name$of  $first")
    elif [ $failed -eq 0 ]; then rows+=("TIMEOUT  $name  $first")
    else rows+=("FAIL  $name  ${secs:+${secs}s  }$first"); fi
  fi
done
[ ${#rows[@]} -gt 0 ] || { echo "run-journeys.sh: no *.journey in $WHAT" >&2; exit 2; }
printf '%s\n' "${rows[@]}" | tee "$OUT/SUMMARY.txt"
verb=passed; [ "$PROVE" = 1 ] && verb="proved that they can fail"
echo "$(( ${#rows[@]} - fails ))/${#rows[@]} journeys $verb (results: $OUT)"
[ $fails -eq 0 ]
