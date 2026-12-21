#!/usr/bin/env bash
# Archives the iPhone app without code signing and wraps it into an unsigned .ipa.
# Users re-sign it with their own Apple ID (Xcode, Sideloadly, AltStore / SideStore).
#
# Usage: VERSION=1.0.0 BUILD_NUMBER=1 scripts/package_ios.sh
# Output: dist/PocketPad-<version>-iPhone-Phone-unsigned.ipa
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
PROJECT="$ROOT/Sender/PocketPad.xcodeproj"
SCHEME="PocketPad"

mkdir -p "$OUT_DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ARCHIVE="$WORK/PocketPad.xcarchive"
echo "==> archiving $SCHEME $VERSION ($BUILD_NUMBER) [unsigned]"
EXTRA_ARGS=()
if [ -n "${EXTRA_SWIFT_FLAGS:-}" ]; then
  # Only needed in restricted sandboxes where the SwiftUI macro plugin cannot spawn.
  EXTRA_ARGS+=("OTHER_SWIFT_FLAGS=$EXTRA_SWIFT_FLAGS")
fi
set +e
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} \
  clean archive \
  > "$WORK/xcodebuild.log" 2>&1
STATUS=$?
set -e
grep -E "error:|\*\* (ARCHIVE|CLEAN) (SUCCEEDED|FAILED)" "$WORK/xcodebuild.log" | tail -20 || true
if [ "$STATUS" -ne 0 ]; then
  echo "error: xcodebuild failed ($STATUS), last lines:"
  tail -40 "$WORK/xcodebuild.log"
  exit "$STATUS"
fi

APP="$ARCHIVE/Products/Applications/$SCHEME.app"
[ -d "$APP" ] || { echo "error: archive did not produce $APP"; exit 1; }

echo "==> packaging unsigned ipa"
STAGE="$WORK/ipa"
mkdir -p "$STAGE/Payload"
cp -R "$APP" "$STAGE/Payload/$SCHEME.app"
rm -rf "$STAGE/Payload/$SCHEME.app/_CodeSignature"

IPA="$OUT_DIR/PocketPad-$VERSION-iPhone-Phone-unsigned.ipa"
rm -f "$IPA"
(cd "$STAGE" && zip -qry "$IPA" Payload)

echo "==> done"
ls -lh "$IPA"
