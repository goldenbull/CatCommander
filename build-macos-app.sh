#!/bin/bash
#
# Builds CatCommander.app (universal: arm64 + x86_64) into ./build, optionally a .dmg.
#
# Usage:
#   ./build-macos-app.sh                  # Release build: build/CatCommander.app
#   ./build-macos-app.sh --config Debug   # Debug build (also: --config=Debug, -c Debug)
#   ./build-macos-app.sh --dmg            # ... plus build/CatCommander-<version>.dmg
#                                         #     (CatCommander-<version>-debug.dmg for Debug)
#   ./build-macos-app.sh --keep-permissions   # skip the permission reset below
#
# Permissions: macOS ties the Accessibility grant (used to catch system shortcuts) and the
# Automation grant (Get Info asks Finder) to the app's signature, and every ad-hoc build has a
# new one. The old entries then stay switched on in System Settings > Privacy & Security but no
# longer work. So after an ad-hoc build this script removes the app's Accessibility, Input
# Monitoring and Automation entries; the app asks again when it next needs them. Builds signed
# with SIGN_IDENTITY keep their grants and are left alone.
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
RESET_PERMISSIONS=true
CONFIGURATION=Release
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dmg) MAKE_DMG=true ;;
        --keep-permissions) RESET_PERMISSIONS=false ;;
        -c|--config)
            [[ $# -ge 2 ]] || { echo "$1 needs a value: Debug or Release" >&2; exit 1; }
            CONFIGURATION="$2"
            shift ;;
        --config=*) CONFIGURATION="${1#--config=}" ;;
        -h|--help) awk 'NR > 1 { if (/^#/) print; else exit }' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done

# Accept any capitalization (debug, DEBUG, ...).
case "$(echo "$CONFIGURATION" | tr '[:upper:]' '[:lower:]')" in
    debug) CONFIGURATION=Debug ;;
    release) CONFIGURATION=Release ;;
    *) echo "Unknown configuration: $CONFIGURATION (use Debug or Release)" >&2; exit 1 ;;
esac

echo "🐱 Building $APP_NAME.app ($CONFIGURATION) for macOS..."

echo "🧹 Cleaning previous output..."
rm -rf "$APP_BUNDLE" "$OUTPUT_DIR"/*.dmg

SIGN_ARGS=(CODE_SIGN_IDENTITY="$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    SIGN_ARGS+=(CODE_SIGN_STYLE=Manual OTHER_CODE_SIGN_FLAGS=--timestamp)
fi

echo "🔨 Building $CONFIGURATION configuration..."
# PLzmaSDK compiles 7-Zip's ARM64 LZMA decoder (src/Asm/arm64/LzmaDecOpt.S) although its C code
# never calls it (Z7_LZMA_DEC_OPT is not defined). The linker then prints "could not associate
# debug note to atom" for each assembler constant in it, about 60 lines per build. They're harmless
# and can't be fixed from here, so they're counted and hidden; every other line is shown. With
# pipefail, a failed build still stops the script.
xcodebuild \
    -project "$PROJECT_DIR/$APP_NAME.xcodeproj" \
    -scheme "$APP_NAME" \
    -configuration "$CONFIGURATION" \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$DERIVED_DATA" \
    "${SIGN_ARGS[@]}" \
    -quiet \
    build 2>&1 \
    | awk '/ld: warning: could not associate debug note to atom/ { hidden++; next }
           { print; fflush() }
           END { if (hidden) printf "   (hid %d harmless linker warnings from PLzmaSDK'"'"'s unused ARM64 assembly)\n", hidden }'

echo "📦 Copying app bundle..."
ditto "$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME.app" "$APP_BUNDLE"

echo "🔏 Verifying code signature..."
codesign --verify --deep --strict "$APP_BUNDLE"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/$APP_NAME")"
echo "✅ $APP_NAME $VERSION $CONFIGURATION ($ARCHS): $APP_BUNDLE"

if $RESET_PERMISSIONS && [[ "$SIGN_IDENTITY" == "-" ]]; then
    BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP_BUNDLE/Contents/Info.plist")"
    echo "🔐 Removing $BUNDLE_ID from Accessibility, Input Monitoring and Automation (old grants no longer match)..."
    for service in Accessibility ListenEvent AppleEvents; do
        tccutil reset "$service" "$BUNDLE_ID" >/dev/null 2>&1 \
            || echo "   (no $service entry to remove)"
    done
fi

if $MAKE_DMG; then
    DMG_SUFFIX=""
    [[ "$CONFIGURATION" == Debug ]] && DMG_SUFFIX="-debug"
    DMG_PATH="$OUTPUT_DIR/$APP_NAME-$VERSION$DMG_SUFFIX.dmg"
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
