#!/usr/bin/env bash
# Build the shipping Madi.app from the Tauri host. madi_release.sh signs,
# notarizes and packages the result; do not distribute this output directly.
set -euo pipefail

OUT="${1:?usage: make_release_app.sh <output-dir>}"
: "${MADI_VERSION:?set MADI_VERSION}"
: "${MADI_BUILD:?set MADI_BUILD}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$DESKTOP/../.." && pwd)"
ENTITLEMENTS="$DESKTOP/src-tauri/Capture.entitlements"
command -v jq >/dev/null || { echo "❌ jq is required" >&2; exit 1; }
[ -d "$DESKTOP/node_modules" ] || npm --prefix "$DESKTOP" ci

# The checked-in configuration stays the isolated parity harness. Derive the
# product from it so window and security settings cannot drift apart.
# MADI_BUNDLE_TRANSLATE_ENGINES=0 leaves out the separately licensed engines.
OVERLAY="$(jq -c --arg version "$MADI_VERSION" --arg build "$MADI_BUILD" \
  --arg engines "${MADI_BUNDLE_TRANSLATE_ENGINES:-1}" --slurpfile macos "$DESKTOP/src-tauri/tauri.macos.conf.json" '{
  productName: "Madi",
  mainBinaryName: "Madi",
  version: $version,
  identifier: "com.companyjupiter.madi",
  app: { windows: (.app.windows | map(if .label == "main" then .title = "Madi" else . end)) },
  bundle: {
    active: true, category: "Productivity", macOS: { bundleVersion: $build },
    externalBin: ($macos[0].bundle.externalBin
      | map(select($engines != "0" or (contains("translate-engine") | not))))
  }
}' "$DESKTOP/src-tauri/tauri.conf.json")"

TARGET="$(cd "$ROOT" && cargo metadata --locked --no-deps --format-version 1 | jq -r .target_directory)"
BUILT="$TARGET/release/bundle/macos/Madi.app"
rm -rf "$BUILT"
(cd "$DESKTOP" && npm run tauri build -- --bundles app --features product --config "$OVERLAY")
[ -d "$BUILT" ] || { echo "❌ Tauri did not produce $BUILT" >&2; exit 1; }

mkdir -p "$OUT"
rm -rf "$OUT/Madi.app"
ditto "$BUILT" "$OUT/Madi.app"
PLIST="$OUT/Madi.app/Contents/Info.plist"
# Same updater and feed as the releases before 1.0.0. Never change the public key again:
# installed copies reject a replacement that drops or changes it.
SPARKLE_DIR="$("$ROOT/apps/macos/scripts/ensure_sparkle.sh")"
mkdir -p "$OUT/Madi.app/Contents/Frameworks"
ditto "$SPARKLE_DIR/Sparkle.framework" "$OUT/Madi.app/Contents/Frameworks/Sparkle.framework"
SPARKLE_KEY="$(cat "$ROOT/apps/macos/scripts/sparkle-public-key")"
CHANNEL="${MADI_CHANNEL:-stable}"
for entry in "MADIFullVersion $MADI_VERSION" "MADIChannel $CHANNEL" "SUPublicEDKey $SPARKLE_KEY" \
  "SUFeedURL https://madi.devart.tv/channels/$CHANNEL/appcast.xml"; do
  /usr/libexec/PlistBuddy -c "Add :${entry%% *} string ${entry#* }" "$PLIST"
done
# Editing the plist invalidates Tauri's signature; reseal for local use.
codesign --force --sign - --entitlements "$ENTITLEMENTS" "$OUT/Madi.app"
"$OUT/Madi.app/Contents/MacOS/Madi" --runtime-layout >/dev/null
echo "✅ $OUT/Madi.app ($MADI_VERSION, build $MADI_BUILD)"
