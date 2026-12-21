#!/usr/bin/env bash
# Builds the macOS menu bar app bundle (PocketPad.app), a zip and a dmg.
#
# Usage: VERSION=1.0.0 BUILD_NUMBER=1 scripts/package_macos.sh
# Output: dist/PocketPad-<version>-Mac-Computer.zip and dist/PocketPad-<version>-Mac-Computer.dmg
# (the .app bundle inside is named 口袋触控板.app)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
APP_NAME="口袋触控板"
EXECUTABLE="PocketPadReceiver"
BUNDLE_ID="com.ch.pocketpad.receiver"
MIN_MACOS="13.0"

mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

echo "==> building $EXECUTABLE $VERSION ($BUILD_NUMBER) [release${UNIVERSAL:+, universal}]"
cd "$ROOT/Receiver"
BUILD_ARGS=(-c release)
if [ "${UNIVERSAL:-0}" = "1" ]; then
  # Universal binary (Apple silicon + Intel); needs both toolchains in the SDK.
  BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi
# shellcheck disable=SC2086
swift build "${BUILD_ARGS[@]}" ${SWIFT_BUILD_FLAGS:-}
# shellcheck disable=SC2086
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path ${SWIFT_BUILD_FLAGS:-})"
BIN="$BIN_DIR/$EXECUTABLE"
[ -x "$BIN" ] || { echo "error: binary not found at $BIN"; exit 1; }

echo "==> generating icon"
ICON_PNG="$STAGE/icon_1024.png"
swift "$ROOT/packaging/make_icon.swift" "$ICON_PNG" >/dev/null
ICONSET="$STAGE/AppIcon.iconset"
mkdir -p "$ICONSET"
for spec in "16 16x16" "32 16x16@2x" "32 32x32" "64 32x32@2x" "128 128x128" "256 128x128@2x" "256 256x256" "512 256x256@2x" "512 512x512" "1024 512x512@2x"; do
  set -- $spec
  sips -z "$1" "$1" "$ICON_PNG" --out "$ICONSET/icon_$2.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$STAGE/AppIcon.icns"

echo "==> assembling $APP_NAME.app"
APP="$STAGE/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXECUTABLE"
cp "$STAGE/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh_CN</string>
	<key>CFBundleDisplayName</key>
	<string>$APP_NAME</string>
	<key>CFBundleExecutable</key>
	<string>$EXECUTABLE</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$APP_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$BUILD_NUMBER</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key>
	<string>$MIN_MACOS</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSBonjourServices</key>
	<array>
		<string>_pocketpad._udp</string>
	</array>
	<key>NSLocalNetworkUsageDescription</key>
	<string>口袋触控板在局域网内接收 iPhone 发来的触摸事件。</string>
</dict>
</plist>
EOF

# Optional sponsor QR codes (packaging/sponsor/sponsor_wechat.png, sponsor_alipay.png).
for name in sponsor_wechat.png sponsor_alipay.png; do
  if [ -f "$ROOT/packaging/sponsor/$name" ]; then
    cp "$ROOT/packaging/sponsor/$name" "$APP/Contents/Resources/$name"
  fi
done

# Ad-hoc signature so Gatekeeper / TCC can identify the bundle.
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "==> packaging zip and dmg"
ZIP="$OUT_DIR/PocketPad-$VERSION-Mac-Computer.zip"
DMG="$OUT_DIR/PocketPad-$VERSION-Mac-Computer.dmg"
rm -f "$ZIP" "$DMG"
ditto -c -k --keepParent "$APP" "$ZIP"

DMG_STAGE="$STAGE/dmg"
mkdir -p "$DMG_STAGE"
cp -R "$APP" "$DMG_STAGE/$APP_NAME.app"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO -quiet "$DMG"

echo "==> done"
ls -lh "$ZIP" "$DMG"
