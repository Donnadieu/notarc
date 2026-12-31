#!/bin/bash
# Release check for passkeys saved on the Mac (iCloud Keychain / Passwords). Omar, Dec 31 2026: NotArc couldn't use
# them. Chromium only talks to macOS's passkeys (ASAuthorizationWebBrowserPublicKeyCredentialManager) when the process
# has the com.apple.developer.web-browser.public-key-credential entitlement (device/fido/mac/icloud_keychain_sys.mm,
# ProcessHasEntitlement); no switch or feature flag turns it on. Apple grants that entitlement per app ID, and macOS
# only launches an app carrying it when the app embeds a Developer ID provisioning profile that includes it.
# This checks the signed app: the entitlement is on, the app ID entitlement names the app, and the embedded profile
# grants both for the same team. (Whether macOS accepts the profile is checked by launching the app:
# scripts/test-signed-media.sh runs right after this in scripts/package.sh.)
# Usage: scripts/check-passkeys.sh <NotArc.app>
set -uo pipefail
APP="${1:?usage: check-passkeys.sh <NotArc.app>}"
KEY=com.apple.developer.web-browser.public-key-credential
FAIL=0
fail() { echo "PASSKEY-CHECK FAIL: $*"; FAIL=1; }

ENT="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null)"
TEAM="${NOTARC_TEAM_ID:-$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')}"  # env: scripts/test-check-passkeys.sh
PROFILE_FILE="$APP/Contents/embedded.provisionprofile"
PROFILE_XML=""
if [ -f "$PROFILE_FILE" ]; then
  PROFILE_XML="$(security cms -D -i "$PROFILE_FILE" 2>/dev/null)" || PROFILE_XML=""
  [ -n "$PROFILE_XML" ] || fail "Contents/embedded.provisionprofile can't be read as a provisioning profile"
else
  fail "no Contents/embedded.provisionprofile (macOS won't launch an app with $KEY without one)"
fi

# One python pass compares the app's entitlements with the profile's (stdin: the two plists, NUL-separated).
while IFS= read -r line; do fail "$line"; done < <(
  printf '%s\0%s' "$ENT" "$PROFILE_XML" | python3 -c '
import plistlib, sys, datetime
key, bundle, team = sys.argv[1], sys.argv[2], sys.argv[3]
ent_xml, prof_xml = sys.stdin.buffer.read().split(b"\0", 1)
def load(x):
    try:
        return plistlib.loads(x[x.index(b"<?xml"):]) if b"<?xml" in x else {}
    except Exception:
        return {}
ent, prof = load(ent_xml), load(prof_xml)
appid = team + "." + bundle
if ent.get(key) is not True:
    print("the app is not signed with " + key + " (Chromium then never offers the Mac'"'"'s passkeys)")
if ent.get("com.apple.application-identifier") != appid:
    print("com.apple.application-identifier is %r, expected %r" % (ent.get("com.apple.application-identifier"), appid))
if prof:
    pe = prof.get("Entitlements", {})
    if pe.get(key) is not True:
        print("the embedded profile does not grant " + key)
    pid = pe.get("com.apple.application-identifier", "")
    if pid != appid and not (pid.endswith(".*") and appid.startswith(pid[:-1])):
        print("the embedded profile is for %r, not %r" % (pid, appid))
    if team not in prof.get("TeamIdentifier", []):
        print("the embedded profile is not for team " + team)
    exp = prof.get("ExpirationDate")
    if exp and exp.replace(tzinfo=None) < datetime.datetime.utcnow():
        print("the embedded profile expired on %s" % exp.date())
' "$KEY" "$BUNDLE_ID" "$TEAM")

if [ "$FAIL" = 0 ]; then echo "PASSKEY-CHECK OK $KEY, profile for $TEAM.$BUNDLE_ID"; fi
exit "$FAIL"
