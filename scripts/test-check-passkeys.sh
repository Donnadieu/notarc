#!/bin/bash
# Tests scripts/check-passkeys.sh on small throwaway bundles (no NotArc build, no network, ~2 s; runs in CI):
#  - signed like NotArc 0.30.26 (no passkey entitlement, no profile)  -> must FAIL (Omar, Dec 31 2026)
#  - entitlement but no embedded profile (macOS wouldn't launch it)    -> must FAIL
#  - a profile that doesn't grant the entitlement, or is for another app -> must FAIL
#  - packaged the way scripts/package.sh does it (scripts/add-passkey-entitlement.sh) with a granting profile -> must pass
# The profiles here are signed with a throwaway self-made certificate: this tests what the check reads, not Apple's
# signature (macOS checks that when the real app launches, in scripts/test-signed-media.sh).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/notarc-passkeys-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
TEAM=TESTTEAM01
BID=io.github.donnadieu.notarc
KEY=com.apple.developer.web-browser.public-key-credential
FAIL=0

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/k.pem" -out "$WORK/c.pem" -days 1 \
  -subj "/CN=NotArc test profile" >/dev/null 2>&1 || { echo "PASSKEY-TEST FAIL: openssl req"; exit 1; }

profile() {  # profile <out> <app id> <grant: 1|0>
  local p="$WORK/p.plist"
  plutil -create xml1 "$p"
  plutil -insert TeamIdentifier -array "$p"
  plutil -insert TeamIdentifier.0 -string "$TEAM" "$p"
  plutil -insert ExpirationDate -date "2099-01-01T00:00:00Z" "$p"
  plutil -insert Entitlements -dictionary "$p"
  plutil -insert Entitlements.com\\.apple\\.application-identifier -string "$2" "$p"
  [ "$3" = 1 ] && plutil -insert "Entitlements.${KEY//./\\.}" -bool YES "$p"
  openssl smime -sign -nodetach -binary -outform DER -signer "$WORK/c.pem" -inkey "$WORK/k.pem" -in "$p" -out "$1"
}

bundle() {  # bundle <name> <with entitlement: 1|0> <profile file or "">
  local app="$WORK/$1.app" ent="$WORK/$1.entitlements"
  mkdir -p "$app/Contents/MacOS"
  cp /usr/bin/true "$app/Contents/MacOS/NotArc"
  plutil -create xml1 "$app/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string "$BID" "$app/Contents/Info.plist"
  plutil -insert CFBundleExecutable -string NotArc "$app/Contents/Info.plist"
  cp "$ROOT/app/NotArc.entitlements" "$ent"
  if [ "$2" = 1 ]; then
    plutil -insert "${KEY//./\\.}" -bool YES "$ent"
    plutil -insert com\\.apple\\.application-identifier -string "$TEAM.$BID" "$ent"
  fi
  [ -n "$3" ] && cp "$3" "$app/Contents/embedded.provisionprofile"
  codesign --force --sign - --entitlements "$ent" "$app" 2>/dev/null
  echo "$app"
}

expect() {  # expect <pass|fail> <label> <app>
  local out rc
  out="$(NOTARC_TEAM_ID=$TEAM "$ROOT/scripts/check-passkeys.sh" "$3")"
  rc=$?
  if { [ "$1" = pass ] && [ $rc != 0 ]; } || { [ "$1" = fail ] && [ $rc = 0 ]; }; then
    echo "PASSKEY-TEST FAIL [$2]: expected $1, got exit $rc"
    echo "$out" | sed 's/^/    /'
    FAIL=1
  else
    echo "PASSKEY-TEST ok [$2] $(head -1 <<<"$out")"
  fi
}

profile "$WORK/good.provisionprofile" "$TEAM.$BID" 1
profile "$WORK/nogrant.provisionprofile" "$TEAM.$BID" 0
profile "$WORK/other.provisionprofile" "$TEAM.com.example.other" 1
expect fail "like 0.30.26" "$(bundle old 0 "")"
expect fail "entitlement, no profile" "$(bundle noprofile 1 "")"
expect fail "profile without the entitlement" "$(bundle nogrant 1 "$WORK/nogrant.provisionprofile")"
expect fail "profile for another app" "$(bundle other 1 "$WORK/other.provisionprofile")"
expect pass "entitlement and its profile" "$(bundle good 1 "$WORK/good.provisionprofile")"
# package.sh's own step: profile embedded and entitlements written by add-passkey-entitlement.sh, then signed.
PKG="$(bundle packaged 0 "")"
"$ROOT/scripts/add-passkey-entitlement.sh" "$PKG" "$WORK/good.provisionprofile" "$ROOT/app/NotArc.entitlements" \
  "$WORK/packaged-out.entitlements" && codesign --force --sign - --entitlements "$WORK/packaged-out.entitlements" "$PKG" 2>/dev/null
expect pass "packaged like package.sh" "$PKG"
if [ "$FAIL" = 0 ]; then echo "PASSKEY-TEST OK"; fi
exit "$FAIL"
