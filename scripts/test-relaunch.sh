#!/bin/bash
# Quit NotArc with tabs open, start it again: ONE window comes back, with the tabs in its sidebar (Omar, Dec 8 2026:
# "I close NotArc and I reopen it. The tabs open like new windows."). For each page style (NotArc's own pages and
# Chrome-style pages, Omar's setting), on its own throwaway home, side by side:
#   1. a first run opens 4 tabs (one pinned, the second shown last) and a tab in another Space, then quits (Cmd+Q's path);
#   2. a normal start counts the windows on screen and checks the tabs, the shown tab, the pin and the Space;
#   3. a start killed with SIGKILL (a crash), then a start that reopens every open tab (crash restore) and checks again.
# Each run also loads an install probe, an extension that opens a tab when Chromium says it was just installed (as the
# Claude extension opens its sign-in page): its tab shows once per Space on the very first run, never on a later start
# or Space switch (Omar, Dec 18 2026: a Claude sign-in page opened every time he opened NotArc or switched Spaces).
# Uses only test files in the throwaway homes; never touches your real NotArc. About 45 s.
#
#   scripts/test-relaunch.sh [path/to/NotArc.app]
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="${1:-$HERE/../build/Release/NotArc.app}"
BIN="$APP/Contents/MacOS/NotArc"
[ -x "$BIN" ] || { echo "no NotArc at $APP"; exit 2; }
LOG="${NOTARC_RELAUNCH_LOGDIR:-$(mktemp -d -t notarc-relaunch)}"
mkdir -p "$LOG"
export NOTARC_SELFTEST_ONLY=relaunch
# Silent and off the real camera and mic: every test run gets --mute-audio and --use-fake-device-for-media-stream from
# NotArc itself; this check asks for no media, so Chromium may answer any request too (--use-fake-ui-for-media-stream).
export NOTARC_FAKE_MEDIA_UI=1
START=$(date +%s)

run() {  # <home> <log> <args...>: one run with a hard stop
  local home="$1" log="$2"; shift 2
  CFFIXED_USER_HOME="$home" TMPDIR="$home/tmp/" perl -e 'alarm 60; exec @ARGV' "$BIN" "$@" > "$log" 2>&1
}

one_style() {  # <pages 0|1>
  local pages="$1" home="$LOG/home-pages$1" out="$LOG/pages$1"
  python3 "$HERE/make-test-home.py" "$home" >/dev/null || return 2
  mkdir -p "$home/tmp"
  export NOTARC_CHROME_PAGES="$pages"
  run "$home" "$out-save.log" --selftest
  run "$home" "$out-clean.log" --selftest-reload
  # A crash with the tabs open: the first run again, SIGKILLed with its own helper processes (never anyone else's).
  NOTARC_RELAUNCH_CRASH=1 CFFIXED_USER_HOME="$home" TMPDIR="$home/tmp/" "$BIN" --selftest > "$out-crash.log" 2>&1 &
  local pid=$! i=0
  while [ $i -lt 80 ] && ! grep -q '^SELFTEST-RELAUNCH-SAVED ' "$out-crash.log"; do sleep 0.25; i=$((i + 1)); done
  sleep 1
  local kids; kids=$(pgrep -P "$pid")
  kill -9 "$pid" $kids 2>/dev/null; wait "$pid" 2>/dev/null
  sleep 1
  run "$home" "$out-restore.log" --selftest-reload
}

one_style 0 &
P0=$!
one_style 1 &
P1=$!
wait $P0 $P1

RC=0
check() {  # <log> <crashed 0|1> <label>
  local line; line=$(grep -h '^SELFTEST-RELAUNCH ' "$1")
  local saved; saved=$(grep -h '^SELFTEST-RELAUNCH-SAVED ' "${1%-*}-save.log")
  local ok=1
  for want in "crashedLastTime=$2" "windows=1 " "extraWindows=0 " "tabs=4 " "shown=https://relaunch.notarc.test/2 " \
              "pinned=1 " "otherSpace=1 " "focused=1 " "extensionTabs=0"; do
    echo "$line" | grep -qF -- "$want" || { ok=0; echo "  missing: $want"; }
  done
  echo "$saved" | grep -qF "tabs=4 " || { ok=0; echo "  first run didn't save 4 tabs: ${saved:-no line}"; }
  # Extension tabs show only with Chrome-style pages (own pages load no extensions outside test runs).
  case "$1" in *pages1-*) echo "$saved" | grep -qF "probeTabs=2" ||
    { ok=0; echo "  the install probe didn't open its tab once per Space on the first run: ${saved:-no line}"; } ;; esac
  if grep -h '^SELFTEST-REALPROFILE ' "$1" | grep -q 'isolatedHome=0\|Untouched=0'; then ok=0; echo "  REAL PROFILE TOUCHED"; fi
  if [ "$ok" = 1 ]; then echo "RELAUNCH-OK $3: $line"; else
    echo "RELAUNCH-FAILED $3: ${line:-no SELFTEST-RELAUNCH line}"
    grep -h '^SELFTEST-RELAUNCH-DEBUG .*visible=1 parent=0' "$1" | sed 's/^/  /'
    RC=1
  fi
}
check "$LOG/pages0-clean.log" 0 "own pages, after a quit"
check "$LOG/pages0-restore.log" 1 "own pages, after a crash"
check "$LOG/pages1-clean.log" 0 "Chrome-style pages, after a quit"
check "$LOG/pages1-restore.log" 1 "Chrome-style pages, after a crash"
echo "RELAUNCH-TIME secs=$(( $(date +%s) - START )) logs=$LOG"
exit $RC
