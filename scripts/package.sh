#!/bin/bash
# Build a distributable NotArc disk image from build/Release/NotArc.app.
# Usage: scripts/package.sh [output-dir]   (default: dist/)
#
# Releases are signed with a Developer ID Application certificate (hardened runtime), notarized by Apple and stapled,
# so macOS opens them without asking. Signing happens inside-out: CEF's dylibs, the framework, every
# "NotArc Helper*.app", then the app. The app is notarized and stapled first (the updater copies it out of the dmg),
# then the dmg is signed, notarized and stapled too.
#
# Settings (environment, nothing secret lives in this repo):
#   NOTARC_SIGN_ID         codesign identity; default: the first "Developer ID Application" identity in the keychain
#   NOTARC_NOTARY_PROFILE  `xcrun notarytool store-credentials` profile name (required)
#   NOTARC_ADHOC=1         local test builds only: ad-hoc signature, no notarization (never publish these)
#   NOTARC_PROVISIONING_PROFILE  a Developer ID provisioning profile for io.github.donnadieu.notarc that grants
#                          com.apple.developer.web-browser.public-key-credential (Apple grants it to browsers on
#                          request). Set: the app embeds it and is signed with that entitlement, so sites can use the
#                          passkeys saved on the Mac (iCloud Keychain / Passwords); scripts/check-passkeys.sh checks it.
#                          Unset: no Mac passkeys, and the script says so. macOS won't launch an app that carries the
#                          entitlement without the profile, so it is never added on its own.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/build/Release/NotArc.app"
OUT="${1:-$ROOT/dist}"
[ -d "$SRC" ] || { echo "Build first: $SRC not found" >&2; exit 1; }

ADHOC="${NOTARC_ADHOC:-0}"
if [ "$ADHOC" = 1 ]; then
  ID="-"
else
  ID="${NOTARC_SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)}"
  [ -n "$ID" ] || { echo "No Developer ID Application identity found (set NOTARC_SIGN_ID, or NOTARC_ADHOC=1 for a local build)" >&2; exit 1; }
  PROFILE="${NOTARC_NOTARY_PROFILE:-}"
  [ -n "$PROFILE" ] || { echo "Set NOTARC_NOTARY_PROFILE to a notarytool keychain profile" >&2; exit 1; }
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$SRC/Contents/Info.plist")"
ARCH="$(lipo -archs "$SRC/Contents/MacOS/NotArc" | tr ' ' '-')"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

ditto "$SRC" "$STAGE/NotArc.app"
APP="$STAGE/NotArc.app"
FW="$APP/Contents/Frameworks/Chromium Embedded Framework.framework"

# Incremental builds re-run the framework copy, leaving self-referencing links
# (Versions/A/A, Resources/Resources, Libraries/Libraries) that break code signing.
find "$FW" -type l ! -exec test -e {} \; -print -delete

sign() {  # sign <entitlements or ""> <path>
  local ent="$1"; shift
  if [ "$ADHOC" = 1 ]; then
    codesign --force --sign - "$@"
  elif [ -n "$ent" ]; then
    codesign --force --options runtime --timestamp --entitlements "$ent" --sign "$ID" "$@"
  else
    codesign --force --options runtime --timestamp --sign "$ID" "$@"
  fi
}

# Sign inside-out: nested code first, the app bundle last.
for lib in "$FW/Libraries/"*.dylib; do sign "" "$lib"; done
sign "" "$FW"
for helper in "$APP/Contents/Frameworks/"*.app; do sign "$ROOT/app/helper.entitlements" "$helper"; done
APP_ENT="$ROOT/app/NotArc.entitlements"
PASSKEY_PROFILE="${NOTARC_PROVISIONING_PROFILE:-}"
if [ -n "$PASSKEY_PROFILE" ] && [ "$ADHOC" != 1 ]; then
  # Mac passkeys: embed the profile (before signing, so it is sealed) and add the entitlements it grants.
  APP_ENT="$STAGE/NotArc-passkeys.entitlements"
  "$ROOT/scripts/add-passkey-entitlement.sh" "$APP" "$PASSKEY_PROFILE" "$ROOT/app/NotArc.entitlements" "$APP_ENT"
fi
sign "$APP_ENT" "$APP"
codesign --verify --deep --strict "$APP"
# Camera/mic usage strings and entitlements on the app and every helper (a hardened-runtime build without them is
# killed by macOS when a site starts the camera).
if [ "$ADHOC" = 1 ]; then "$ROOT/scripts/check-signing.sh" "$APP" --adhoc; else "$ROOT/scripts/check-signing.sh" "$APP"; fi
if [ "$APP_ENT" != "$ROOT/app/NotArc.entitlements" ]; then
  "$ROOT/scripts/check-passkeys.sh" "$APP"
else
  echo "Passkeys saved on the Mac: OFF in this build (no NOTARC_PROVISIONING_PROFILE; see scripts/check-passkeys.sh)"
fi

notarize() {  # notarize <file to submit> <label>
  local log="$STAGE/notary-$2.log" sub="" try
  # Network hiccups (upload or status-poll timeouts) retry; Apple's own verdict (Invalid/Rejected) doesn't.
  for try in 1 2 3; do
    xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait 2>&1 | tee "$log" || true
    grep -q "status: \(Accepted\|Invalid\|Rejected\)" "$log" && break
    sub=$(sed -n 's/^ *id: \([0-9a-f-]*\).*/\1/p' "$log" | head -1)
    if [ -n "$sub" ] && grep -q "Successfully uploaded" "$log"; then  # uploaded: wait for that submission
      for _ in 1 2 3; do
        xcrun notarytool wait "$sub" --keychain-profile "$PROFILE" 2>&1 | tee "$log" || true
        grep -q "status: \(Accepted\|Invalid\|Rejected\)" "$log" && break 2
        sleep 20
      done
    fi
    echo "notarytool: no verdict (attempt $try), retrying" >&2; sleep 30
  done
  if ! grep -q "status: Accepted" "$log"; then
    local sub; sub=$(sed -n 's/^ *id: \([0-9a-f-]*\).*/\1/p' "$log" | head -1)
    [ -n "$sub" ] && xcrun notarytool log "$sub" --keychain-profile "$PROFILE" >&2 || true
    echo "Notarization of $2 failed" >&2; exit 1
  fi
}

if [ "$ADHOC" != 1 ]; then
  ditto -c -k --keepParent "$APP" "$STAGE/NotArc-notarize.zip"
  notarize "$STAGE/NotArc-notarize.zip" app
  rm -f "$STAGE/NotArc-notarize.zip"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  # The notarized app itself must open the camera and mic like Meet does, in both page modes (Nov 19 2026).
  "$ROOT/scripts/test-signed-media.sh" "$APP" || { echo "camera/mic check failed on the notarized app" >&2; exit 1; }
  # Default browser (Nov 20 2026): http/https and HTML types declared; links handed over by Launch Services land as tabs.
  python3 "$ROOT/scripts/test-open-links.py" "$APP" || { echo "open-links check failed on the notarized app" >&2; exit 1; }
fi

mkdir -p "$OUT" "$STAGE/dmg"
mv "$APP" "$STAGE/dmg/"
ln -s /Applications "$STAGE/dmg/Applications"
DMG="$OUT/NotArc-$VERSION-$ARCH.dmg"
hdiutil create -volname "NotArc $VERSION" -srcfolder "$STAGE/dmg" -format ULMO -ov "$DMG" >/dev/null

if [ "$ADHOC" != 1 ]; then
  codesign --force --timestamp --sign "$ID" "$DMG"
  notarize "$DMG" dmg
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
fi

(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "$DMG"
