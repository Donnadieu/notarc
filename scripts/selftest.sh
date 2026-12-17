#!/bin/bash
# The self-test suite, in under 3 minutes: runs the four parts of the hidden self-test side by side
# (NOTARC_SELFTEST_SHARD=1 to 4), each in its own throwaway home and temp folder, then checks every line.
# Parts: 1 timed checks before 75 s, 4 timed checks from 75 s (the hang check, Live Folders), 2 late checks then the
# second half of the serial checks, 3 the first half of the serial checks. NOTARC_SELFTEST_SHARDS=2 runs two halves.
#
#   scripts/selftest.sh [path/to/NotArc.app] [passes]
#
# Fails when a check prints a 0, a half ends early (no SELFTEST-REALPROFILE line), a check listed in
# scripts/selftest-checks.txt didn't run, or a pass takes longer than NOTARC_SELFTEST_LIMIT seconds (default 180).
# NOTARC_SELFTEST_SHARDS=1 runs the whole suite in one process instead (the old way, about 5 minutes).
# This Mac, Dec 2 2026: 4 parts 109 s, 2 halves 155 to 165 s, one process about 285 s.
# NOTARC_SELFTEST_LOGDIR keeps the logs there (default: a new temp folder, printed at the end), each with a .times
# copy whose lines start with the seconds since that half started: to find where the time goes.
# NOTARC_SELFTEST_HALF="k ..." runs only those parts (CI runs them on two Macs); then the check that every listed
# check ran waits for all the parts' logs: scripts/check-selftest.py --expect scripts/selftest-checks.txt <all logs>.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="${1:-$HERE/../build/Release/NotArc.app}"
PASSES="${2:-1}"
LIMIT="${NOTARC_SELFTEST_LIMIT:-180}"
SHARDS="${NOTARC_SELFTEST_SHARDS:-4}"
export NOTARC_SELFTEST_SHARDS="$SHARDS"
LOGDIR="${NOTARC_SELFTEST_LOGDIR:-$(mktemp -d -t notarc-selftest)}"
BIN="$APP/Contents/MacOS/NotArc"
[ -x "$BIN" ] || { echo "no NotArc at $APP"; exit 2; }
mkdir -p "$LOGDIR"
WORK=$(mktemp -d -t notarc-selftest-homes)
trap 'rm -rf "$WORK"' EXIT
RC=0
for p in $(seq 1 "$PASSES"); do
  STAMP=$(date +%H%M%S)
  START=$(date +%s)
  PIDS=(); LOGS=()
  # NOTARC_SELFTEST_HALF lists the parts to run: numbers for parts 1 to 4, parity1 to parity4 for the Arc parity
  # runs below (CI's parity jobs), "parity" for all four. Unset: everything.
  HALVES=$(seq 1 "$SHARDS"); PARITY="parity1 parity2 parity3 parity4"
  if [ -n "${NOTARC_SELFTEST_HALF:-}" ]; then
    HALVES=""; PARITY=""
    for w in $NOTARC_SELFTEST_HALF; do
      case "$w" in
        parity) PARITY="parity1 parity2 parity3 parity4" ;;
        parity*) PARITY="$PARITY $w" ;;
        *) HALVES="$HALVES $w" ;;
      esac
    done
  fi
  for s in $HALVES; do
    HOME_DIR="$WORK/p$p-s$s"
    python3 "$HERE/make-test-home.py" "$HOME_DIR" >/dev/null || exit 2
    mkdir -p "$HOME_DIR/tmp"
    LOG="$LOGDIR/selftest-$STAMP-p$p-s$s.log"
    SHARD=""; [ "$SHARDS" -gt 1 ] && SHARD="$s"
    # A hard stop well past the limit, so a hung half can't hold the Mac.
    CFFIXED_USER_HOME="$HOME_DIR" TMPDIR="$HOME_DIR/tmp/" NOTARC_SELFTEST_SHARD="$SHARD" \
      perl -e 'alarm 360; exec @ARGV' "$BIN" --selftest 2>&1 | STAMPS="${LOG%.log}.times" perl -MTime::HiRes=time -ne \
      'BEGIN { $| = 1; $t = time; open(T, ">", $ENV{STAMPS}) or die; select((select(T), $| = 1)[0]) }
       print; printf T "%6.1f %s", time - $t, $_' > "$LOG" &
    PIDS+=($!); LOGS+=("$LOG")
  done
  # The Arc parity part (app/parity_selftests.mm), with Chrome-style pages on, beside the others. On CI it has two jobs
  # of its own, two runs each (NOTARC_SELFTEST_HALF="parity1 parity2" and "parity3 parity4"): beside parts 1-2 or 3-4
  # on a 3-core CI Mac it pushed that job past 3 minutes (Dec 15 2026), four runs at once in one job made timed checks
  # fail, and three side by side went past the 120 s stop on a slow CI Mac (Dec 16 2026).
  if [ -n "$PARITY" ]; then
    # Four runs, about a quarter each (app/parity_selftests.mm): as one, two, then three runs they reached the 120 s
    # stop on CI.
    for half in $PARITY; do
      HOME_DIR="$WORK/p$p-$half"
      python3 "$HERE/make-test-home.py" "$HOME_DIR" >/dev/null || exit 2
      mkdir -p "$HOME_DIR/tmp"
      LOG="$LOGDIR/selftest-$STAMP-p$p-$half.log"
      CFFIXED_USER_HOME="$HOME_DIR" TMPDIR="$HOME_DIR/tmp/" NOTARC_SELFTEST_ONLY=$half NOTARC_CHROME_PAGES=1 \
        perl -e 'alarm 120; exec @ARGV' "$BIN" --selftest 2>&1 | STAMPS="${LOG%.log}.times" perl -MTime::HiRes=time -ne \
        'BEGIN { $| = 1; $t = time; open(T, ">", $ENV{STAMPS}) or die; select((select(T), $| = 1)[0]) }
         print; printf T "%6.1f %s", time - $t, $_' > "$LOG" &
      PIDS+=($!); LOGS+=("$LOG")
    done
  fi
  # The window and sidebar part (app/window_sidebar_selftests.mm, sections 2, 3, 20, 21), on its own so the parity
  # part stays inside its 120 s; with NOTARC_SELFTEST_HALF it runs with parts 3-4 (the half without the parity part).
  if [ -z "${NOTARC_SELFTEST_HALF:-}" ] || [ "${NOTARC_SELFTEST_HALF%% *}" = "3" ]; then
    HOME_DIR="$WORK/p$p-winside"
    python3 "$HERE/make-test-home.py" "$HOME_DIR" >/dev/null || exit 2
    mkdir -p "$HOME_DIR/tmp"
    LOG="$LOGDIR/selftest-$STAMP-p$p-winside.log"
    CFFIXED_USER_HOME="$HOME_DIR" TMPDIR="$HOME_DIR/tmp/" NOTARC_SELFTEST_ONLY=winside NOTARC_CHROME_PAGES=1 \
      perl -e 'alarm 120; exec @ARGV' "$BIN" --selftest > "$LOG" 2>&1 &
    PIDS+=($!); LOGS+=("$LOG")
  fi
  EXITS=""
  for pid in "${PIDS[@]}"; do wait "$pid"; EXITS="$EXITS $?"; done
  SECS=$(( $(date +%s) - START ))
  if [ -n "${NOTARC_SELFTEST_HALF:-}" ]; then
    echo "pass $p: part(s) $NOTARC_SELFTEST_HALF of $SHARDS, exits:$EXITS, $SECS s"
    python3 "$HERE/check-selftest.py" --expect-some "$HERE/selftest-checks.txt" "${LOGS[@]}" || RC=1
  else
    echo "pass $p: ${SHARDS} side by side, exits:$EXITS, $SECS s"
    python3 "$HERE/check-selftest.py" --expect "$HERE/selftest-checks.txt" "${LOGS[@]}" || RC=1
  fi
  if [ "$SECS" -gt "$LIMIT" ]; then
    echo "FAIL SELFTEST-TIME secs=$SECS limit=$LIMIT: the suite must finish in $LIMIT s (Omar's 3-minute rule)"; RC=1
  else
    echo "SELFTEST-TIME secs=$SECS limit=$LIMIT ok"
  fi
done
echo "logs: $LOGDIR"
exit $RC
