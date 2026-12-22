#!/usr/bin/env bash
# sign_notarize.sh — Developer ID sign (inner→outer), notarize, staple.
# Prereqs: Apple Developer Program, a "Developer ID Application" cert in the
# login keychain, and an app-specific password (or a notarytool keychain profile).
#
# Env:
#   SIGN_ID   "Developer ID Application: NAME (TEAMID)"
#   APPLE_ID  your Apple ID email
#   TEAM_ID   10-char team id
#   APP_PW    app-specific password  (or set NOTARY_PROFILE for a stored profile)
#   NOTARY_KEY, NOTARY_KEY_ID, NOTARY_ISSUER  App Store Connect API key triplet
set -euo pipefail
APP="${1:?usage: sign_notarize.sh <path/to/Sovereign.app>}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENT="${SIGN_ENTITLEMENTS:-$HERE/../Sovereign/Sovereign.entitlements}"
: "${SIGN_ID:?set SIGN_ID}"

echo "[1/4] sign embedded executables (inner first)"
# Sign every executable except the main app executable. This includes optional
# engines such as translate-engine and prevents a newly bundled helper from
# being left ad-hoc signed in a release build.
MAIN_EXEC="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
while IFS= read -r -d '' exe; do
  [ "$(basename "$exe")" = "$MAIN_EXEC" ] && continue
  codesign --force --options runtime --timestamp \
    --entitlements "$ENT" --sign "$SIGN_ID" "$exe"
done < <(find "$APP/Contents/MacOS" -type f -perm -111 -print0)
# metallib lives in Resources/ (make_app.sh) or MacOS/ (assemble_bundle.sh);
# sign whichever exists. In Resources/ the outer bundle signature already seals
# it — signing here is harmless and keeps --strict happy for the MacOS/ layout.
for mlib in "$APP/Contents/Resources/whisper.metallib" "$APP/Contents/MacOS/whisper.metallib"; do
  [ -f "$mlib" ] && codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$mlib"
done
if [ -d "$APP/Contents/Frameworks/Sparkle.framework" ]; then
  SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
  [ -d "$SPARKLE/Versions/B/XPCServices/Downloader.xpc" ] \
    && codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
  [ -d "$SPARKLE/Versions/B/XPCServices/Installer.xpc" ] \
    && codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
  [ -d "$SPARKLE/Versions/B/Updater.app" ] \
    && codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$SPARKLE/Versions/B/Updater.app"
  [ -f "$SPARKLE/Versions/B/Autoupdate" ] \
    && codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$SPARKLE/Versions/B/Autoupdate"
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$SPARKLE"
fi

echo "[2/4] sign the app bundle (no --deep; inner already signed)"
codesign --force --options runtime --timestamp \
  --entitlements "$ENT" --sign "$SIGN_ID" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "[3/4] notarize"
ZIP="${APP%.app}.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
if [ -n "${NOTARY_PROFILE:-}" ]; then
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
elif [ -n "${NOTARY_KEY:-}" ]; then
  : "${NOTARY_KEY_ID:?set NOTARY_KEY_ID}"; : "${NOTARY_ISSUER:?set NOTARY_ISSUER}"
  xcrun notarytool submit "$ZIP" --key "$NOTARY_KEY" \
    --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait
else
  : "${APPLE_ID:?set APPLE_ID}"; : "${TEAM_ID:?set TEAM_ID}"; : "${APP_PW:?set APP_PW}"
  xcrun notarytool submit "$ZIP" \
    --apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$APP_PW" --wait
fi
rm -f "$ZIP"

echo "[4/4] staple"
xcrun stapler staple "$APP"
spctl -a -vvv --type exec "$APP" || true
echo "✅ signed + notarized: $APP"
