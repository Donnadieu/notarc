#!/bin/bash
# Session restore after a crash: run the self-test's second half once (leaves SelfTestSidebar.json with a marker tab
# open and shown), then start the reload phase, kill it with SIGKILL (a crash), start it again and
# check that it noticed the crash, reloaded the open tabs and reopened the marker tab.
# Uses only the self-test files; never touches your real sidebar or profiles.
set -u
APP="${1:-build/Release/NotArc.app}/Contents/MacOS/NotArc"
LOG=$(mktemp -d)
# Test runs refuse the real home (they'd touch your own NotArc profile): make a throwaway one unless given.
if [ -z "${CFFIXED_USER_HOME:-}" ]; then
  export CFFIXED_USER_HOME="$LOG/home"
  python3 "$(dirname "$0")/make-test-home.py" "$CFFIXED_USER_HOME" >/dev/null || exit 1
fi
# The first run is the self-test's second half (NOTARC_SELFTEST_SHARD=2, about 2.5 minutes): it drags the Favorites,
# opens the marker tab and sets the two logins. The whole suite (NOTARC_RESTORE_SHARD= empty) takes about 5 minutes.
NOTARC_SELFTEST_SHARD="${NOTARC_RESTORE_SHARD-2}" perl -e 'alarm 280; exec @ARGV' "$APP" --selftest > "$LOG/phase1.log" 2>&1
"$APP" --selftest-reload > "$LOG/crash.log" 2>&1 &
PID=$!
sleep 6
# Only this run's own processes (its helpers are its children), never by name: that could hit your own NotArc or
# another test run.
KIDS=$(pgrep -P $PID)
kill -9 $PID $KIDS 2>/dev/null; wait $PID 2>/dev/null
sleep 2
perl -e 'alarm 90; exec @ARGV' "$APP" --selftest-reload > "$LOG/restore.log" 2>&1
if grep -h '^SELFTEST-REALPROFILE ' "$LOG"/*.log | grep -q 'isolatedHome=0\|Untouched=0'; then
  echo "REAL PROFILE TOUCHED (logs in $LOG)"; exit 1
fi
LINE=$(grep SELFTEST-RESTORE "$LOG/restore.log")
echo "$LINE"
# The Favorites order the self-test left by drag (one swap) must come back after the restart.
FAVS=$(grep -o 'SELFTEST-FAVORDER-DEBUG saved=[^ ]*' "$LOG/phase1.log" | sed 's/.*saved=//')
FAVOK=0; [ -n "$FAVS" ] && echo "$LINE" | grep -qF -- "$FAVS" && FAVOK=1
echo "favorites order kept after restart: $FAVOK ($FAVS)"
if echo "$LINE" | grep -q "crashedLastTime=1" && echo "$LINE" | grep -q "shown=https://example.org/session-restore-marker" &&
   ! echo "$LINE" | grep -q "restored=0 " && echo "$LINE" | grep -q "sessionLogin=1 savedLogin=1" && [ "$FAVOK" = 1 ]; then
  echo "SESSION-RESTORE OK"
else
  echo "SESSION-RESTORE FAILED (logs in $LOG)"; exit 1
fi
