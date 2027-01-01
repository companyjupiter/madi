#!/usr/bin/env bash
# Fail-fast structural checks before an app is signed and notarized.
set -euo pipefail

APP="${1:?usage: verify_release_bundle.sh <Madi.app> <full-version> [bundled|absent]}"
EXPECTED_VERSION="${2:?usage: verify_release_bundle.sh <Madi.app> <full-version> [bundled|absent]}"
TRANSLATE_ENGINES="${3:-bundled}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLIST="$APP/Contents/Info.plist"

translation=(
  "$APP/Contents/MacOS/translate-engine-4b"
  "$APP/Contents/MacOS/translate-engine-2b"
)
# their binary license allows redistribution only with its text alongside
translation_license="$APP/Contents/Resources/TRANSLATE_ENGINE_LICENSE.md"

required=(
  "$APP/Contents/MacOS/Madi"
  "$APP/Contents/MacOS/madi-audio-decode"
  "$APP/Contents/MacOS/transcribe"
  "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
  "$APP/Contents/Resources/assets-small/WHISPER_BPE.bin"
  "$APP/Contents/Resources/assets-small/mel_filters.bin"
  "$APP/Contents/Resources/assets-small/resnet34_diar.bin"
  "$APP/Contents/Resources/assets-small/kaldi_melbank.bin"
  "$APP/Contents/Resources/assets-small/silero_vad.bin"
  "$APP/Contents/Resources/assets-small/pyannote_osd.bin"
  "$APP/Contents/Resources/assets-small/suppress_tokens.bin"
  "$APP/Contents/Resources/LICENSE"
  "$APP/Contents/Resources/NOTICE"
  "$APP/Contents/Resources/THIRD_PARTY_LICENSES.md"
  "$PLIST"
)
case "$TRANSLATE_ENGINES" in
  bundled) required+=("${translation[@]}" "$translation_license") ;;
  absent)
    for path in "${translation[@]}" "$translation_license"; do
      [ ! -e "$path" ] || { echo "❌ source-only bundle unexpectedly contains $path" >&2; exit 1; }
    done
    ;;
  *) echo "❌ translate engines must be bundled or absent" >&2; exit 1 ;;
esac
for path in "${required[@]}"; do
  [ -s "$path" ] || { echo "❌ missing or empty: $path" >&2; exit 1; }
done

ACTUAL_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :MADIFullVersion' "$PLIST")"
[ "$ACTUAL_VERSION" = "$EXPECTED_VERSION" ] || {
  echo "❌ bundle version is $ACTUAL_VERSION, expected $EXPECTED_VERSION" >&2
  exit 1
}
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
[ "$BUNDLE_ID" = com.companyjupiter.madi ] || {
  echo "❌ unexpected bundle identifier: $BUNDLE_ID" >&2
  exit 1
}
# Installed releases refuse a Sparkle update without their public key.
UPDATE_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST" 2>/dev/null || true)"
[ "$UPDATE_KEY" = "$(cat "$HERE/sparkle-public-key")" ] || {
  echo "❌ SUPublicEDKey does not match the shipped updater key" >&2
  exit 1
}
FEED_URL="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$PLIST" 2>/dev/null || true)"
[[ "$FEED_URL" =~ ^https://madi\.devart\.tv/channels/(stable|beta|rc)/appcast\.xml$ ]] || {
  echo "❌ unexpected update feed: $FEED_URL" >&2
  exit 1
}
MINIMUM_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")"

privacy_keys=(
  NSMicrophoneUsageDescription
  NSScreenCaptureUsageDescription
  NSAudioCaptureUsageDescription
)
for key in "${privacy_keys[@]}"; do
  value="$(/usr/libexec/PlistBuddy -c "Print :$key" "$PLIST" 2>/dev/null || true)"
  [ -n "$value" ] || {
    echo "❌ bundle privacy description is missing: $key" >&2
    exit 1
  }
done

executables=(
  "$APP/Contents/MacOS/Madi"
  "$APP/Contents/MacOS/madi-audio-decode"
  "$APP/Contents/MacOS/transcribe"
)
[ "$TRANSLATE_ENGINES" = absent ] || executables+=("${translation[@]}")
for executable in "${executables[@]}"; do
  file "$executable" | grep -q 'arm64' || {
    echo "❌ release executable is not arm64: $executable" >&2; exit 1;
  }
  ACTUAL_MINIMUM="$(xcrun vtool -show-build "$executable" | awk '$1 == "minos" { print $2; exit }')"
  [ "$ACTUAL_MINIMUM" = "$MINIMUM_OS" ] || {
    echo "❌ $(basename "$executable") targets macOS $ACTUAL_MINIMUM, bundle declares $MINIMUM_OS" >&2
    exit 1
  }
done

echo "✅ release bundle structure verified ($ACTUAL_VERSION, arm64, macOS $MINIMUM_OS+)"
