#!/bin/bash
# GitHub/local distribution: no Apple account, certificate, or notarization.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"
CONFIGURATION="${CONFIGURATION:-Release}"
DERIVED_DATA_PATH="${MAC_DERIVED_DATA_PATH:-$ROOT/build/DerivedDataApp}"
OUTPUT="$ROOT/build/mac"
NAME=Audia-macOS-arm64

if [ "${1:-}" = "--help" ]; then
    echo "Usage: ./build_mac.sh [--build-only]"
    echo "Builds Apple silicon Catalyst app; default also creates a DMG, ZIP and checksums."
    echo "Prerequisites: Xcode, Python 3, brew install gnu-sed pkg-config autoconf automake libtool"
    exit 0
fi
if [ -n "${1:-}" ] && [ "$1" != "--build-only" ]; then
    echo "Unknown option: $1" >&2
    exit 1
fi
python3 "$ROOT/scripts/generate_localizations.py"
bash "$ROOT/scripts/prepare_mac_ffmpeg.sh"
mkdir -p "$OUTPUT"
xcodebuild -resolvePackageDependencies -project "$ROOT/Audia.xcodeproj" \
    -scheme Audia-Mac -derivedDataPath "$DERIVED_DATA_PATH"
python3 "$ROOT/scripts/normalize_catalyst_frameworks.py" "$DERIVED_DATA_PATH/SourcePackages/artifacts"
VERSION_ARGS=()
if [ -n "${CURRENT_PROJECT_VERSION:-}" ]; then VERSION_ARGS+=("CURRENT_PROJECT_VERSION=$CURRENT_PROJECT_VERSION"); fi
if [ -n "${MARKETING_VERSION:-}" ]; then VERSION_ARGS+=("MARKETING_VERSION=$MARKETING_VERSION"); fi
xcodebuild -project "$ROOT/Audia.xcodeproj" -scheme Audia-Mac \
    -configuration "$CONFIGURATION" -derivedDataPath "$DERIVED_DATA_PATH" \
    -destination 'generic/platform=macOS,variant=Mac Catalyst' \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES SKIP_SWIFTLINT=YES \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    DEVELOPMENT_TEAM="" CODE_SIGN_ENTITLEMENTS="" \
    ${VERSION_ARGS[@]+"${VERSION_ARGS[@]}"} build

BUILT_APP="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION-maccatalyst/Audia.app"
test -f "$BUILT_APP/Contents/MacOS/Audia"
rm -rf "$OUTPUT/Audia.app"
ditto "$BUILT_APP" "$OUTPUT/Audia.app"
APP="$OUTPUT/Audia.app"
# Apple silicon requires a valid code signature, but an ad-hoc signature needs
# no identity and does not imply Developer ID signing or Apple notarization.
find "$APP" -name '*.mobileprovision' -delete
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
ARCHITECTURES="$(lipo -archs "$APP/Contents/MacOS/Audia")"
if [ "$ARCHITECTURES" != arm64 ]; then
    echo "Unexpected app architectures: $ARCHITECTURES" >&2
    exit 1
fi
xcrun vtool -show-build "$APP/Contents/MacOS/Audia" | grep -q MACCATALYST
echo "Built locally signed arm64 Catalyst app: $APP"
if [ "${1:-}" = "--build-only" ]; then exit 0; fi

STAGING="$OUTPUT/dmg-staging"
rm -rf "$STAGING"
mkdir -p "$STAGING"
ditto "$APP" "$STAGING/Audia.app"
ln -s /Applications "$STAGING/Applications"
cp "$ROOT/docs/MACOS_INSTALL.md" "$STAGING/Install Audia.txt"
cp "$ROOT/LICENSE" "$STAGING/LICENSE.txt"
rm -f "$OUTPUT/$NAME.dmg" "$OUTPUT/$NAME.zip"
hdiutil create -volname Audia -srcfolder "$STAGING" -ov -format UDZO "$OUTPUT/$NAME.dmg"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUTPUT/$NAME.zip"
(
    cd "$OUTPUT"
    shasum -a 256 "$NAME.dmg" "$NAME.zip" > SHA256SUMS.txt
)
echo "GitHub release files: $OUTPUT/$NAME.dmg, $OUTPUT/$NAME.zip, $OUTPUT/SHA256SUMS.txt"
echo "These artifacts are ad-hoc signed, not notarized; see docs/MACOS_INSTALL.md."
