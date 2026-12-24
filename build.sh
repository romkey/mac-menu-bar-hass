#!/bin/bash
# Builds HassMenu.app into ./build.
#   ./build.sh install   also copies it to ~/Applications and launches it
#   ./build.sh release   builds for Apple silicon and Intel, and makes a zip to publish
#
# Environment for release builds that open without a Gatekeeper warning:
#   SIGN_IDENTITY    a "Developer ID Application: ..." identity (default: ad-hoc)
#   NOTARY_PROFILE   a profile saved with "xcrun notarytool store-credentials"
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="HassMenu"
BUNDLE_ID="local.hassmenu"
VERSION="1.1"
APP="build/${APP_NAME}.app"

MODE="${1:-}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

if [[ -n "$NOTARY_PROFILE" && "$SIGN_IDENTITY" == "-" ]]; then
    echo "NOTARY_PROFILE needs SIGN_IDENTITY set to a Developer ID Application identity" >&2
    exit 1
fi

BUILD_ARGS=(-c release)
if [[ "$MODE" == "release" ]]; then
    BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi
swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
if [[ "$MODE" == "release" ]]; then
    # Debug symbols contain paths from the machine that built the app.
    strip -S -x "$APP/Contents/MacOS/$APP_NAME"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>${APP_NAME}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>HassMenu connects to your Home Assistant server on your local network.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key><true/>
        <key>NSAllowsLocalNetworking</key><true/>
    </dict>
</dict>
</plist>
PLIST

if [[ "$SIGN_IDENTITY" == "-" ]]; then
    # Ad-hoc sign so macOS will run it locally.
    codesign --force --sign - "$APP"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi
echo "Built $APP"

if [[ "$MODE" == "release" ]]; then
    ZIP="build/${APP_NAME}-${VERSION}.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    if [[ -n "$NOTARY_PROFILE" ]]; then
        xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
        # Staple the ticket to the app, then zip it again so the download includes it.
        xcrun stapler staple "$APP"
        rm -f "$ZIP"
        ditto -c -k --keepParent "$APP" "$ZIP"
    fi
    echo "Packaged $ZIP"
fi

if [[ "$MODE" == "install" ]]; then
    mkdir -p "$HOME/Applications"
    pkill -x "$APP_NAME" 2>/dev/null || true
    rm -rf "$HOME/Applications/${APP_NAME}.app"
    cp -R "$APP" "$HOME/Applications/"
    echo "Installed to ~/Applications/${APP_NAME}.app"
    open "$HOME/Applications/${APP_NAME}.app"
fi
