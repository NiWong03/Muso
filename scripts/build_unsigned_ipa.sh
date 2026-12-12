#!/bin/sh
set -eu

# Builds an unsigned Muso.ipa on macOS for AltStore Classic / SideStore sideloading
# without altering Xcode project signing settings for direct Xcode deployment.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build}"
DERIVED_DIR="$BUILD_DIR/DerivedData"
PAYLOAD_DIR="$BUILD_DIR/Payload"
IPA_PATH="${IPA_PATH:-$BUILD_DIR/Muso.ipa}"
SCHEME="${SCHEME:-MusoStarter}"
CONFIGURATION="${CONFIGURATION:-Release}"

rm -rf "$PAYLOAD_DIR" "$IPA_PATH"
mkdir -p "$PAYLOAD_DIR"

echo "==> Building unsigned $SCHEME ($CONFIGURATION) for iOS..."
xcodebuild \
  -project "$ROOT_DIR/MusoStarter.xcodeproj" \
  -scheme "$SCHEME" \
  -configuration "$CONFIGURATION" \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED_DIR" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  AD_HOC_CODE_SIGNING_ALLOWED=NO \
  clean build

APP_PATH="$DERIVED_DIR/Build/Products/${CONFIGURATION}-iphoneos/MusoStarter.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Error: Built app bundle not found at $APP_PATH" >&2
  exit 1
fi

cp -R "$APP_PATH" "$PAYLOAD_DIR/MusoStarter.app"

echo "==> Packaging $IPA_PATH..."
(
  cd "$BUILD_DIR"
  zip -qry "$IPA_PATH" Payload
)

rm -rf "$PAYLOAD_DIR"

SIZE_BYTES=$(wc -c < "$IPA_PATH" | tr -d ' ')
echo "==> Done! Created unsigned IPA:"
echo "    Path: $IPA_PATH"
echo "    Size: $SIZE_BYTES bytes"
echo "    Install via AltStore Classic, SideStore, or publish to GitHub Releases."
