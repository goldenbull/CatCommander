#!/bin/bash
#
# Builds a Release CatCommander.app (universal: arm64 + x86_64) into ./build, optionally a .dmg.
#
# Usage:
#   ./build-macos-app.sh            # build/CatCommander.app
#   ./build-macos-app.sh --dmg      # ... plus build/CatCommander-<version>.dmg
#
# Signing: ad-hoc ("-") by default, which runs on this Mac. To ship to other Macs, set
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
# (the hardened runtime is already enabled in the project, as notarization requires).

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="CatCommander"
OUTPUT_DIR="$PROJECT_DIR/build"
DERIVED_DATA="$OUTPUT_DIR/DerivedData"
APP_BUNDLE="$OUTPUT_DIR/$APP_NAME.app"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

MAKE_DMG=false
for arg in "$@"; do
    case "$arg" in
        --dmg) MAKE_DMG=true ;;
        -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

echo "🐱 Building $APP_NAME.app for macOS..."

echo "🧹 Cleaning previous output..."
rm -rf "$APP_BUNDLE" "$OUTPUT_DIR"/*.dmg

SIGN_ARGS=(CODE_SIGN_IDENTITY="$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    SIGN_ARGS+=(CODE_SIGN_STYLE=Manual OTHER_CODE_SIGN_FLAGS=--timestamp)
fi

echo "🔨 Building Release configuration..."
xcodebuild \
    -project "$PROJECT_DIR/$APP_NAME.xcodeproj" \
    -scheme "$APP_NAME" \
    -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$DERIVED_DATA" \
    "${SIGN_ARGS[@]}" \
    -quiet \
    build

echo "📦 Copying app bundle..."
ditto "$DERIVED_DATA/Build/Products/Release/$APP_NAME.app" "$APP_BUNDLE"

echo "🔏 Verifying code signature..."
codesign --verify --deep --strict "$APP_BUNDLE"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/$APP_NAME")"
echo "✅ $APP_NAME $VERSION ($ARCHS): $APP_BUNDLE"

if $MAKE_DMG; then
    DMG_PATH="$OUTPUT_DIR/$APP_NAME-$VERSION.dmg"
    STAGING="$(mktemp -d)"
    trap 'rm -rf "$STAGING"' EXIT

    echo "💿 Creating disk image..."
    ditto "$APP_BUNDLE" "$STAGING/$APP_NAME.app"
    ln -s /Applications "$STAGING/Applications"
    hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov -quiet "$DMG_PATH"
    if [[ "$SIGN_IDENTITY" != "-" ]]; then
        codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH"
    fi
    echo "✅ Disk image: $DMG_PATH"
fi

echo ""
echo "🚀 Run:     open \"$APP_BUNDLE\""
echo "📥 Install: cp -R \"$APP_BUNDLE\" /Applications/"
