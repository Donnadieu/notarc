#!/bin/bash
# Mac passkeys (iCloud Keychain / Passwords), before the app is signed: embeds a Developer ID provisioning profile that
# grants com.apple.developer.web-browser.public-key-credential, and writes the app's entitlements with that key and the
# app ID the profile is for. Used by scripts/package.sh (NOTARC_PROVISIONING_PROFILE) and scripts/test-check-passkeys.sh.
# Usage: scripts/add-passkey-entitlement.sh <NotArc.app> <profile> <base entitlements> <out entitlements>
set -euo pipefail
APP="$1" PROFILE="$2" BASE="$3" OUT="$4"
[ -f "$PROFILE" ] || { echo "Provisioning profile not found: $PROFILE" >&2; exit 1; }
PLIST="$(mktemp "${TMPDIR:-/tmp}/notarc-profile-XXXXXX")"
trap 'rm -f "$PLIST"' EXIT
security cms -D -i "$PROFILE" >"$PLIST" 2>/dev/null || { echo "Not a provisioning profile: $PROFILE" >&2; exit 1; }
TEAM="$(plutil -extract TeamIdentifier.0 raw -o - "$PLIST")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist")"
cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
cp "$BASE" "$OUT"
# plutil reads dots as a key path: escape them.
plutil -insert 'com\.apple\.developer\.web-browser\.public-key-credential' -bool YES "$OUT"
plutil -insert 'com\.apple\.application-identifier' -string "$TEAM.$BUNDLE_ID" "$OUT"
plutil -insert 'com\.apple\.developer\.team-identifier' -string "$TEAM" "$OUT"
